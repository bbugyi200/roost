import Foundation
import RoostCore
import RoostIPC

struct InstallRequest {
    var kind: InstallKind
    var dryRun: Bool
    var json: Bool
    var yes: Bool
    var expectPlan: String?
    var from: String?
    var owner: String?
    var globals: GlobalOptions
}

enum Installer {
    static func run(_ request: InstallRequest, context: CLIContext) -> CLIResult {
        let theme = makeTheme(request.globals, context)
        let render = makeRender(theme, context)
        do {
            return try execute(request, context: context, render: render)
        } catch let failure as InstallFailure {
            return failureResult(failure, json: request.json, render: render)
        } catch {
            return CLIResult(
                exitCode: 1, stdout: "", stderr: "roost: \(error.localizedDescription)\n")
        }
    }

    private static func execute(
        _ request: InstallRequest, context: CLIContext, render: RenderContext
    ) throws -> CLIResult {
        let env = context.install
        let ownerUID = try resolveOwner(request: request, env: env)
        let staleAgent = staleAgentContext(ownerUID: ownerUID, layout: env.layout, env: env)
        let fromDirectory = request.from ?? env.host.executableDirectory
        let ownerConfig = loadOwnerConfig(uid: ownerUID, context: context, host: env.host)
        let policy = PolicyFile(policy: ownerConfig.policy, ownerUID: ownerUID)
        // Uninstall only removes; it must not require --from binaries.
        // (Production /usr/local/bin holds roost but not roostd.)
        let binaries: InstallBinaries?
        if request.kind == .install {
            binaries = try env.payload.load(from: fromDirectory)
            if ownerUID != MachineLayout.rootUID, binaries?.appFiles.isEmpty == true {
                throw InstallFailure.missingAppBundle(fromDirectory)
            }
        } else {
            binaries = nil
        }
        var app = try buildAppContext(
            kind: request.kind,
            ownerUID: ownerUID,
            binaries: binaries,
            layout: env.layout,
            env: env)
        var observed = observe(layout: env.layout, fileSystem: env.fileSystem, kind: request.kind)
        completeAppContext(app: &app, observed: &observed, layout: env.layout, env: env)
        if let staleAgent {
            observed[staleAgent.plistPath] = staleAgent.observed
        }
        let desired: [DesiredFile]
        if request.kind == .install {
            guard let binaries else {
                throw InstallFailure.missingBinaries(fromDirectory)
            }
            desired = try InstallPlanner.desiredFiles(
                layout: env.layout, binaries: binaries, policy: policy)
        } else {
            desired = []
        }
        let loaded = Set(
            InstallPlanner.jobs(layout: env.layout).filter {
                env.launchctl.isLoaded($0.label, domain: nil)
            }
            .map(\.label))
        let plan = InstallPlanner.plan(
            kind: request.kind,
            desired: desired,
            observed: observed,
            loaded: loaded,
            layout: env.layout,
            ownerUID: ownerUID,
            policy: policy,
            fromDirectory: fromDirectory,
            app: app,
            staleAgent: staleAgent
        )
        if let expected = request.expectPlan, expected != plan.hash {
            throw InstallFailure.hashMismatch(expected: expected, actual: plan.hash)
        }
        if request.kind == .install, sessionIsActive(env.session) {
            throw InstallFailure.activeSession
        }

        let sudoArgv = makeSudoArgv(
            kind: request.kind, plan: plan, host: env.host, from: fromDirectory,
            ownerUID: ownerUID)
        let stdout = try renderOutput(
            plan: plan, request: request, sudoArgv: sudoArgv, render: render, session: env.session)

        if plan.converged {
            return CLIResult(exitCode: 0, stdout: stdout)
        }
        if request.dryRun {
            return CLIResult(exitCode: 0, stdout: stdout)
        }
        if env.host.euid != 0 {
            return CLIResult(exitCode: 1, stdout: stdout)
        }
        if !request.yes {
            guard env.host.stdinIsTTY else { throw InstallFailure.needsConfirmation }
            guard env.host.confirm(Copy.installApplyPrompt()) else {
                throw InstallFailure.needsConfirmation
            }
        }
        var applied = stdout
        if request.kind == .uninstall {
            let end = try prepareUninstall(env.session)
            if end == .foreignFlag {
                applied =
                    Renderer.notice(Copy.uninstallForeignFlag(), context: render) + applied
            }
        }
        try apply(plan: plan, env: env)
        try verify(plan: plan, env: env)
        return CLIResult(exitCode: 0, stdout: applied)
    }

    static func resolveOwner(_ spec: String?, host: any InstallHost) throws -> UInt32 {
        if let spec {
            guard let uid = host.resolveUser(spec) else {
                throw InstallFailure.ownerNotFound(spec)
            }
            return uid
        }
        if host.euid == 0 {
            if let sudoUID = host.sudoUID { return sudoUID }
            throw InstallFailure.unresolvedOwner
        }
        return host.uid
    }

    private static func resolveOwner(request: InstallRequest, env: InstallEnvironment) throws
        -> UInt32
    {
        if let spec = request.owner {
            return try resolveOwner(spec, host: env.host)
        }
        // Uninstall reads the owner back from the installed policy when no
        // --owner is given, so re-running without flags targets the same user.
        if request.kind == .uninstall,
            let owner = storedPolicy(env: env)?.ownerUID
        {
            return owner
        }
        return try resolveOwner(nil, host: env.host)
    }

    private static func storedPolicy(env: InstallEnvironment) -> PolicyFile? {
        guard let observed = env.fileSystem.observe(env.layout.policyURL.path).contents else {
            return nil
        }
        return try? JSONDecoder().decode(PolicyFile.self, from: observed)
    }

    private static func staleAgentContext(
        ownerUID: UInt32, layout: MachineLayout, env: InstallEnvironment
    ) -> InstallStaleAgentContext? {
        guard let uid = storedPolicy(env: env)?.ownerUID,
            uid != MachineLayout.rootUID,
            uid != ownerUID,
            let home = env.host.homeDirectory(forUID: uid)
        else {
            return nil
        }
        let domain = MachineLayout.guiDomain(uid: uid)
        let plistPath = layout.agentPlistPath(homeDirectory: home)
        return InstallStaleAgentContext(
            uid: uid,
            domain: domain,
            plistPath: plistPath,
            loaded: env.launchctl.isLoaded(MachineLayout.appLabel, domain: domain),
            observed: env.fileSystem.observe(plistPath))
    }

    private static func buildAppContext(
        kind: InstallKind,
        ownerUID: UInt32,
        binaries: InstallBinaries?,
        layout: MachineLayout,
        env: InstallEnvironment
    ) throws -> InstallAppContext {
        if ownerUID == MachineLayout.rootUID {
            return .skippedApp
        }
        guard let home = env.host.homeDirectory(forUID: ownerUID) else {
            throw InstallFailure.ownerNotFound("\(ownerUID)")
        }
        let ownerGID = env.host.primaryGroup(forUID: ownerUID) ?? MachineLayout.wheelGID
        let plistPath = layout.agentPlistPath(homeDirectory: home)
        let domain = MachineLayout.guiDomain(uid: ownerUID)
        let agentLoaded = env.launchctl.isLoaded(MachineLayout.appLabel, domain: domain)
        let guiAvailable = env.launchctl.guiDomainAvailable(uid: ownerUID)
        switch kind {
        case .install:
            let appFiles = InstallPlanner.desiredAppFiles(
                layout: layout, appFiles: binaries?.appFiles ?? [])
            let agentPlist = InstallPlanner.desiredAgentPlist(
                layout: layout, plistPath: plistPath, ownerUID: ownerUID, ownerGID: ownerGID,
                executablePath: layout.appExecutablePath)
            return InstallAppContext(
                appFiles: appFiles,
                agentPlist: agentPlist,
                agentPlistObserved: env.fileSystem.observe(plistPath),
                agentLoaded: agentLoaded,
                guiAvailable: guiAvailable)
        case .uninstall:
            // Uninstall removes; contents are never written, so no payload.
            let agentPlist = DesiredFile(
                path: plistPath, contents: Data(), mode: MachineLayout.plistMode, uid: ownerUID,
                gid: ownerGID)
            return InstallAppContext(
                agentPlist: agentPlist,
                agentPlistObserved: env.fileSystem.observe(plistPath),
                agentLoaded: agentLoaded,
                guiAvailable: guiAvailable,
                appInstalled: env.fileSystem.observe(layout.appURL.path).exists)
        }
    }

    /// Observes every desired app path, lists the installed tree, and
    /// records installed files with no desired counterpart as extras.
    private static func completeAppContext(
        app: inout InstallAppContext,
        observed: inout [String: ObservedFile],
        layout: MachineLayout,
        env: InstallEnvironment
    ) {
        if app.skipped { return }
        if let plist = app.agentPlist, let seen = app.agentPlistObserved {
            observed[plist.path] = seen
        }
        for file in app.appFiles {
            observed[file.path] = env.fileSystem.observe(file.path)
        }
        let base = layout.appURL.path + "/"
        let desired = Set(app.appFiles.map(\.path))
        var extras: [String] = []
        for entry in env.fileSystem.listTree(layout.appURL.path) {
            if entry.isDirectory { continue }
            observed[entry.path] = entry
            if !desired.contains(entry.path), entry.path.hasPrefix(base) {
                extras.append(entry.path)
            }
        }
        app.appExtraPaths = extras.sorted()
    }

    static func sessionIsActive(_ session: any InstallSessionProbe) -> Bool {
        if let snapshot = session.currentSnapshot(), snapshot.active { return true }
        return session.recordExists()
    }

    static func observe(
        layout: MachineLayout, fileSystem: any InstallFileSystem, kind: InstallKind
    ) -> [String: ObservedFile] {
        var paths = [
            layout.cliBinaryURL.path,
            layout.daemonBinaryURL.path,
            layout.roostdPlistURL.path,
            layout.failsafePlistURL.path,
            layout.policyURL.path,
        ]
        if kind == .uninstall {
            paths.append(contentsOf: [
                layout.daemonBinaryURL.deletingLastPathComponent().path,
                layout.policyDirectoryURL.path,
                layout.dbDirectoryURL.path,
                layout.runDirectoryURL.path,
            ])
        }
        var observed: [String: ObservedFile] = [:]
        for path in paths {
            observed[path] = fileSystem.observe(path)
        }
        return observed
    }

    private static func loadOwnerConfig(
        uid: UInt32, context: CLIContext, host: any InstallHost
    ) -> Config {
        if context.usesInjectedInstallConfig { return context.config }
        let home = host.homeDirectory(forUID: uid) ?? ""
        if let loaded = try? Config.load(environment: [:], homeDirectory: home) {
            return loaded.config
        }
        return Config()
    }

    private static func prepareUninstall(_ session: any InstallSessionProbe) throws
        -> UninstallEndResult
    {
        let result = session.endForUninstall()
        if result == .failedClear { throw InstallFailure.clearFailed }
        return result
    }

    static func apply(plan: InstallPlan, env: InstallEnvironment) throws {
        let files = Dictionary(uniqueKeysWithValues: plan.files.map { ($0.path, $0) })
        for action in plan.actions {
            switch action.kind {
            case .bootout:
                try env.launchctl.bootout(action.label ?? "", domain: action.domain)
            case .write:
                guard let path = action.path, let file = files[path] else {
                    throw InstallFailure.io("write is missing contents for \(action.path ?? "")")
                }
                try env.fileSystem.write(
                    file.path, data: file.contents, mode: file.mode, uid: file.uid, gid: file.gid)
            case .remove:
                guard let path = action.path else { continue }
                try env.fileSystem.remove(path)
            case .bootstrap:
                try env.launchctl.bootstrap(
                    label: action.label ?? "", plist: action.path ?? "", domain: action.domain)
            case .kickstart:
                try env.launchctl.kickstart(action.label ?? "", domain: action.domain)
            case .replaceBundle:
                try applyBundleReplace(plan: plan, env: env)
            }
        }
    }

    /// Atomically replaces the whole bundle: writes the desired tree to
    /// `/Applications/.Roost.app.new`, renames the current tree aside,
    /// renames the new tree in, then deletes the old one.
    static func applyBundleReplace(plan: InstallPlan, env: InstallEnvironment) throws {
        let layout = env.layout
        let dest = layout.appURL.path
        let staging = layout.appStagingURL.path
        let backup = layout.appBackupURL.path
        let files = plan.files.filter { $0.path.hasPrefix(dest + "/") }
        if env.fileSystem.observe(staging).exists {
            try env.fileSystem.remove(staging)
        }
        for file in files {
            let relative = String(file.path.dropFirst(dest.count + 1))
            try env.fileSystem.write(
                staging + "/" + relative, data: file.contents, mode: file.mode, uid: file.uid,
                gid: file.gid)
        }
        if env.fileSystem.observe(dest).exists {
            if env.fileSystem.observe(backup).exists {
                try env.fileSystem.remove(backup)
            }
            try env.fileSystem.move(dest, to: backup)
        }
        try env.fileSystem.move(staging, to: dest)
        if env.fileSystem.observe(backup).exists {
            try env.fileSystem.remove(backup)
        }
    }

    static func verify(plan: InstallPlan, env: InstallEnvironment) throws {
        if let domain = plan.previousAgentDomain,
            env.launchctl.isLoaded(MachineLayout.appLabel, domain: domain)
        {
            throw InstallFailure.verifyFailed("\(domain)/\(MachineLayout.appLabel) is loaded")
        }
        if let plist = plan.previousAgentPlistPath,
            env.fileSystem.observe(plist).exists
        {
            throw InstallFailure.verifyFailed("\(plist) still exists")
        }
        switch plan.kind {
        case .install:
            for file in plan.files {
                let observed = env.fileSystem.observe(file.path)
                guard observed.exists, observed.sha256 == file.contentSHA256,
                    observed.mode == file.mode, observed.uid == file.uid, observed.gid == file.gid
                else {
                    throw InstallFailure.verifyFailed("hash mismatch for \(file.path)")
                }
            }
            for job in InstallPlanner.jobs(layout: env.layout) {
                try env.launchctl.printJob(job.label, domain: job.domain)
            }
            if plan.actions.contains(where: {
                $0.kind == .bootstrap && $0.domain != nil
            }) {
                try verifyAgentLoaded(plan: plan, env: env)
            }
            guard let snapshot = env.session.waitUntilReachable(timeout: 10),
                snapshot.daemon.reachable
            else {
                throw InstallFailure.verifyFailed("daemon did not become reachable")
            }
            if snapshot.daemon.version != RoostCLI.version {
                throw InstallFailure.verifyFailed(
                    "daemon.version \(snapshot.daemon.version) != \(RoostCLI.version)")
            }
        case .uninstall:
            if let domain = plan.agentDomain,
                env.launchctl.isLoaded(MachineLayout.appLabel, domain: domain)
            {
                throw InstallFailure.verifyFailed("\(domain)/\(MachineLayout.appLabel) is loaded")
            }
            if let plist = plan.agentPlistPath,
                env.fileSystem.observe(plist).exists
            {
                throw InstallFailure.verifyFailed("\(plist) still exists")
            }
            if let app = plan.appPath, env.fileSystem.observe(app).exists {
                throw InstallFailure.verifyFailed("\(app) still exists")
            }
            for job in InstallPlanner.jobs(layout: env.layout) {
                if env.launchctl.isLoaded(job.label, domain: job.domain) {
                    throw InstallFailure.verifyFailed("\(job.label) is still loaded")
                }
            }
            let leftovers = [
                env.layout.cliBinaryURL.path,
                env.layout.daemonBinaryURL.path,
                env.layout.roostdPlistURL.path,
                env.layout.failsafePlistURL.path,
                env.layout.policyURL.path,
                env.layout.dbDirectoryURL.path,
                env.layout.runDirectoryURL.path,
            ]
            for path in leftovers where env.fileSystem.observe(path).exists {
                throw InstallFailure.verifyFailed("\(path) still exists")
            }
        }
    }

    private static func verifyAgentLoaded(plan: InstallPlan, env: InstallEnvironment) throws {
        let deadline = Date().addingTimeInterval(10)
        repeat {
            do {
                try env.launchctl.printJob(MachineLayout.appLabel, domain: plan.agentDomain)
                return
            } catch {
                if Date() >= deadline { break }
                Thread.sleep(forTimeInterval: 0.5)
            }
        } while true
        throw InstallFailure.verifyFailed(
            "\(plan.agentDomain ?? "gui")/\(MachineLayout.appLabel) did not load")
    }

    static func makeSudoArgv(
        kind: InstallKind, plan: InstallPlan, host: any InstallHost, from: String,
        ownerUID: UInt32
    ) -> [String] {
        [
            "sudo", host.executablePath, kind.rawValue, "--yes", "--expect-plan", plan.hash,
            "--from", from, "--owner", "\(ownerUID)",
        ]
    }

    private static func renderOutput(
        plan: InstallPlan, request: InstallRequest, sudoArgv: [String], render: RenderContext,
        session: any InstallSessionProbe
    ) throws -> String {
        var notice = ""
        if request.kind == .uninstall, session.currentSnapshot()?.problem?.code == "foreign_flag" {
            notice = Renderer.notice(Copy.uninstallForeignFlag(), context: render)
        }
        if request.json {
            return notice
                + (try JSONOutput.encode(
                    InstallJSON(
                        planHash: plan.hash,
                        converged: plan.converged,
                        ownerUID: plan.ownerUID,
                        changes: plan.actions.map(InstallChangeJSON.init),
                        policy: InstallPolicyJSON(plan.policy),
                        sudoArgv: sudoArgv
                    )))
        }
        if plan.converged {
            return notice + Renderer.alreadyConverged(context: render)
        }
        return notice
            + Renderer.installPlan(
                plan, sudoArgv: sudoArgv, showSudo: true, context: render)
    }

    private static func failureResult(
        _ failure: InstallFailure, json: Bool, render: RenderContext
    ) -> CLIResult {
        let pair: (String, String)
        switch failure {
        case .missingBinaries(let directory):
            pair = Copy.installMissingBinaries(directory)
        case .missingAppBundle(let directory):
            pair = Copy.installMissingAppBundle(directory)
        case .unresolvedOwner:
            pair = Copy.installOwnerMissing()
        case .ownerNotFound(let spec):
            pair = Copy.installOwnerNotFound(spec)
        case .activeSession:
            pair = Copy.installActiveSession()
        case .hashMismatch(let expected, let actual):
            pair = Copy.installHashMismatch(actual: actual, expected: expected)
        case .needsConfirmation:
            pair = Copy.installNeedsYes()
        case .clearFailed:
            pair = Copy.uninstallClearFailed()
        case .verifyFailed(let detail):
            pair = Copy.installVerifyFailed(detail)
        case .io(let detail):
            pair = (detail, "roost install --dry-run")
        }
        if json {
            return CLIResult(
                exitCode: 1, stdout: "",
                stderr: "roost: \(pair.0)\n")
        }
        return CLIResult(
            exitCode: 1, stdout: Renderer.usage(pair.0, hint: pair.1, context: render), stderr: "")
    }
}

private struct InstallJSON: Encodable {
    var schemaVersion = 1
    var planHash: String
    var converged: Bool
    var ownerUID: UInt32
    var changes: [InstallChangeJSON]
    var policy: InstallPolicyJSON
    var sudoArgv: [String]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case planHash = "plan_hash"
        case converged
        case ownerUID = "owner_uid"
        case changes
        case policy
        case sudoArgv = "sudo_argv"
    }
}

private struct InstallChangeJSON: Encodable {
    var action: String
    var path: String?
    var label: String?
    var domain: String?

    init(_ action: InstallAction) {
        self.action = action.kind.rawValue
        self.path = action.path
        self.label = action.label
        self.domain = action.domain
    }

    // Omit nil members so system-domain entries encode exactly as before.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(action, forKey: .action)
        try container.encodeIfPresent(path, forKey: .path)
        try container.encodeIfPresent(label, forKey: .label)
        try container.encodeIfPresent(domain, forKey: .domain)
    }

    enum CodingKeys: String, CodingKey {
        case action
        case path
        case label
        case domain
    }
}

private struct InstallPolicyJSON: Encodable {
    var maxDurationS: Int
    var minFloorPct: Int
    var ownerUID: UInt32?

    init(_ policy: PolicyFile) {
        self.maxDurationS = Int(policy.maxDurationSeconds.rounded())
        self.minFloorPct = policy.minFloorPercent
        self.ownerUID = policy.ownerUID
    }

    enum CodingKeys: String, CodingKey {
        case maxDurationS = "max_duration_s"
        case minFloorPct = "min_floor_pct"
        case ownerUID = "owner_uid"
    }
}

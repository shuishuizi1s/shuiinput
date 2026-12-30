import Foundation
import ShuiShuiLogic

/// Provisions bundled RimeData (including precompiled build/*.bin artifacts) offline.
public enum RimeDataProvisioner {
    public static let currentBundleVersion = "2026.1.11"
    #if os(macOS)
    private static let grammarFileName = "wanxiang-lts-zh-hans.gram"
    #else
    private static let grammarFileName = "zh-hans-t-essay-bgw.gram"
    #endif

    private static let requiredBuildFiles: [String] = {
        var files: [String] = [
            "default.yaml",
            "shuishui_pinyin.schema.yaml",
            "shuishui_pinyin.table.bin",
            "shuishui_pinyin.prism.bin",
            "shuishui_pinyin_typo.schema.yaml",
            "shuishui_pinyin_typo.prism.bin",
            "shuishui_pinyin_smart.schema.yaml",
            "shuishui_pinyin_smart.prism.bin",
            "shuishui_t9.schema.yaml",
            "shuishui_t9.prism.bin",
            "wubi86.schema.yaml",
            "wubi86.table.bin",
            "wubi86.prism.bin",
        ]
        #if os(macOS)
        files += [
            "shuishui_double_flypy.schema.yaml",
            "shuishui_double_flypy.prism.bin",
            "shuishui_double_zrm.schema.yaml",
            "shuishui_double_zrm.prism.bin",
            "shuishui_double_mspy.schema.yaml",
            "shuishui_double_mspy.prism.bin",
            "shuishui_double_sogou.schema.yaml",
            "shuishui_double_sogou.prism.bin",
        ]
        #endif
        return files
    }()

    public struct Directories: Sendable {
        public let sharedDataDir: URL
        public let userDataDir: URL
        public let logDir: URL
    }

    public static func directories() -> Directories {
        let base = writableRimeBaseDirectory()
        return Directories(
            sharedDataDir: base.appendingPathComponent("SharedData", isDirectory: true),
            userDataDir: base.appendingPathComponent("UserData", isDirectory: true),
            logDir: base.appendingPathComponent("Logs", isDirectory: true)
        )
    }

    /// Always uses the process's private Application Support container so librime's LevelDB
    /// userdb POSIX file locks (`*.userdb/LOCK`) never reside inside the App Group shared
    /// container, preventing iOS RunningBoard `0xdead10cc` termination on screenshot or suspend.
    private static func writableRimeBaseDirectory() -> URL {
        let fm = FileManager.default
        let root = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        #if os(macOS)
        let dir = (ProcessInfo.processInfo.environment["SS_TEST_ROOT"].map { URL(fileURLWithPath: $0) } ?? root)
            .appendingPathComponent("ShuiShuiInput/Rime", isDirectory: true)
        #else
        let dir = root.appendingPathComponent("Rime", isDirectory: true)
        #endif
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static func hasPrebuiltArtifacts(in userDataDir: URL) -> Bool {
        let fm = FileManager.default
        let buildDir = userDataDir.appendingPathComponent("build", isDirectory: true)
        #if os(macOS)
        // Existing Mac installations need to provision the new lookup schema on upgrade.
        guard fm.fileExists(atPath: buildDir.appendingPathComponent("mac_wubi_lookup.schema.yaml").path),
              fm.fileExists(atPath: buildDir.appendingPathComponent("wubi86.reverse.bin").path)
        else { return false }
        #endif
        return requiredBuildFiles.allSatisfy { file in
            fm.fileExists(atPath: buildDir.appendingPathComponent(file).path)
        }
    }

    @discardableResult
    public static func provisionIfNeeded(
        bundle: Bundle = .main,
        preferences: PreferencesStore = PreferencesStore(),
        force: Bool = false
    ) -> Directories {
        let dirs = directories()
        let fm = FileManager.default
        try? fm.createDirectory(at: dirs.sharedDataDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: dirs.userDataDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: dirs.logDir, withIntermediateDirectories: true)

        let defaultYamlTarget = dirs.sharedDataDir.appendingPathComponent("default.yaml")
        let hasDefaultYaml = fm.fileExists(atPath: defaultYamlTarget.path)
        let grammarTarget = dirs.sharedDataDir.appendingPathComponent(grammarFileName)
        let hasGrammar = fm.fileExists(atPath: grammarTarget.path)
        let hasPrebuilt = hasPrebuiltArtifacts(in: dirs.userDataDir)
        let versionFile = dirs.userDataDir.appendingPathComponent(".deployed_version")
        let localVersion = try? String(contentsOf: versionFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let versionMismatch = localVersion != currentBundleVersion
        let needsCopy = force || !hasDefaultYaml || !hasGrammar || !hasPrebuilt || versionMismatch

        guard needsCopy,
              let sourceRoot = locateBundledRimeData(in: bundle) else {
            return dirs
        }

        // Clean stale shared data and prebuilt artifacts on upgrade/redeploy while preserving userdb.
        try? fm.removeItem(at: dirs.sharedDataDir)
        try? fm.createDirectory(at: dirs.sharedDataDir, withIntermediateDirectories: true)
        let dstUserBuild = dirs.userDataDir.appendingPathComponent("build", isDirectory: true)
        try? fm.removeItem(at: dstUserBuild)

        copyDirectoryContents(from: sourceRoot, to: dirs.sharedDataDir, fileManager: fm, excludingTopLevel: ["build"])

        // Ensure default.yaml also exists in userDataDir so librime finds schema_list reliably.
        let srcDefault = sourceRoot.appendingPathComponent("default.yaml")
        let dstUserDefault = dirs.userDataDir.appendingPathComponent("default.yaml")
        if fm.fileExists(atPath: srcDefault.path) {
            try? fm.removeItem(at: dstUserDefault)
            try? fm.copyItem(at: srcDefault, to: dstUserDefault)
        }

        // Copy precompiled build/*.bin & build/*.yaml into userDataDir/build so the keyboard
        // works immediately offline without needing host-app compilation or Full Access.
        let srcBuild = sourceRoot.appendingPathComponent("build", isDirectory: true)
        if fm.fileExists(atPath: srcBuild.path) {
            copyDirectoryContents(from: srcBuild, to: dstUserBuild, fileManager: fm)
        }

        if hasPrebuiltArtifacts(in: dirs.userDataDir) {
            try? currentBundleVersion.write(to: versionFile, atomically: true, encoding: .utf8)
            preferences.rimeDeployedVersion = currentBundleVersion
        }
        return dirs
    }

    public static func resetUserDictionary() {
        let dirs = directories()
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dirs.userDataDir, includingPropertiesForKeys: nil) else {
            return
        }
        for item in items where item.lastPathComponent.hasSuffix(".userdb") || item.lastPathComponent.hasSuffix(".userdb.txt") {
            try? fm.removeItem(at: item)
        }
    }

    private static func locateBundledRimeData(in bundle: Bundle) -> URL? {
        #if os(macOS)
        let resourceNames = ["RimeData"]
        #else
        let resourceNames = ["RimeDataIOS", "RimeData"]
        #endif
        for name in resourceNames {
            if let direct = bundle.url(forResource: name, withExtension: nil) {
                return direct
            }
        }
        // Keyboard extension can fall back to the parent .app bundle if RimeData is packaged there.
        let parentAppURL = bundle.bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        for name in resourceNames {
            let candidate = parentAppURL.appendingPathComponent(name, isDirectory: true)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    private static func copyDirectoryContents(
        from src: URL,
        to dst: URL,
        fileManager fm: FileManager,
        excludingTopLevel: Set<String> = []
    ) {
        let resolvedSrc = src.standardizedFileURL.resolvingSymlinksInPath()
        let srcPrefix = resolvedSrc.path.hasSuffix("/") ? resolvedSrc.path : resolvedSrc.path + "/"
        try? fm.createDirectory(at: dst, withIntermediateDirectories: true)

        guard let enumerator = fm.enumerator(at: resolvedSrc, includingPropertiesForKeys: [.isDirectoryKey]) else {
            return
        }
        for case let fileURL as URL in enumerator {
            let resolvedFile = fileURL.standardizedFileURL.resolvingSymlinksInPath()
            guard resolvedFile.path.hasPrefix(srcPrefix) else { continue }
            let relPath = String(resolvedFile.path.dropFirst(srcPrefix.count))
            guard !relPath.isEmpty else { continue }

            let topComponent = relPath.split(separator: "/", maxSplits: 1).first.map(String.init) ?? relPath
            if excludingTopLevel.contains(topComponent) {
                if ((try? resolvedFile.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false) {
                    enumerator.skipDescendants()
                }
                continue
            }

            let destURL = dst.appendingPathComponent(relPath)
            let isDir = (try? resolvedFile.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                try? fm.createDirectory(at: destURL, withIntermediateDirectories: true)
            } else {
                try? fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.removeItem(at: destURL)
                if resolvedFile.pathExtension == "gram" {
                    // Symlink the large read-only grammar model directly to the app bundle
                    // to avoid duplicating ~366 MB on disk or stalling keyboard startup.
                    if (try? fm.createSymbolicLink(at: destURL, withDestinationURL: resolvedFile)) == nil {
                        try? fm.copyItem(at: resolvedFile, to: destURL)
                    }
                } else {
                    try? fm.copyItem(at: resolvedFile, to: destURL)
                }
            }
        }
    }
}

import AppKit
import Foundation

enum QuickActionInstaller {
    static let workflowName = "Translate Document to English.workflow"
    static let currentSchemaVersion = 2

    static var servicesDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Services", isDirectory: true)
    }

    static var workflowURL: URL {
        servicesDirectory.appendingPathComponent(workflowName, isDirectory: true)
    }

    static var isInstalled: Bool {
        let wflow = workflowURL.appendingPathComponent("Contents/document.wflow")
        guard let data = try? Data(contentsOf: wflow),
              (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) != nil else {
            return false
        }
        return true
    }

    @discardableResult
    static func install() throws -> URL {
        let fm = FileManager.default
        let contentsDir = workflowURL.appendingPathComponent("Contents", isDirectory: true)
        try fm.createDirectory(at: contentsDir, withIntermediateDirectories: true)

        let infoPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        \t<key>NSServices</key>
        \t<array>
        \t\t<dict>
        \t\t\t<key>NSBackgroundColorName</key>
        \t\t\t<string>background</string>
        \t\t\t<key>NSIconName</key>
        \t\t\t<string>NSActionTemplate</string>
        \t\t\t<key>NSMenuItem</key>
        \t\t\t<dict>
        \t\t\t\t<key>default</key>
        \t\t\t\t<string>Translate Document to English</string>
        \t\t\t</dict>
        \t\t\t<key>NSMessage</key>
        \t\t\t<string>runWorkflowAsService</string>
        \t\t\t<key>NSRequiredContext</key>
        \t\t\t<dict>
        \t\t\t\t<key>NSApplicationIdentifier</key>
        \t\t\t\t<string>com.apple.finder</string>
        \t\t\t</dict>
        \t\t\t<key>NSSendFileTypes</key>
        \t\t\t<array>
        \t\t\t\t<string>com.adobe.pdf</string>
        \t\t\t\t<string>org.openxmlformats.wordprocessingml.document</string>
        \t\t\t\t<string>com.microsoft.word.doc</string>
        \t\t\t\t<string>public.rtf</string>
        \t\t\t\t<string>public.plain-text</string>
        \t\t\t</array>
        \t\t</dict>
        \t</array>
        </dict>
        </plist>
        """

        let shellCommand = """
        for f in "$@"; do
            if [ -f "$f" ]; then
                open -b com.michaelanderson.GemmaTranslate "$f"
            fi
        done
        """

        let documentWflow = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        \t<key>AMApplicationBuild</key>
        \t<string>534</string>
        \t<key>AMApplicationVersion</key>
        \t<string>2.10</string>
        \t<key>AMDocumentVersion</key>
        \t<string>2</string>
        \t<key>actions</key>
        \t<array>
        \t\t<dict>
        \t\t\t<key>action</key>
        \t\t\t<dict>
        \t\t\t\t<key>AMAccepts</key>
        \t\t\t\t<dict>
        \t\t\t\t\t<key>Container</key>
        \t\t\t\t\t<string>List</string>
        \t\t\t\t\t<key>Optional</key>
        \t\t\t\t\t<true/>
        \t\t\t\t\t<key>Types</key>
        \t\t\t\t\t<array>
        \t\t\t\t\t\t<string>com.apple.cocoa.string</string>
        \t\t\t\t\t</array>
        \t\t\t\t</dict>
        \t\t\t\t<key>AMActionVersion</key>
        \t\t\t\t<string>2.0.3</string>
        \t\t\t\t<key>AMApplication</key>
        \t\t\t\t<array>
        \t\t\t\t\t<string>Automator</string>
        \t\t\t\t</array>
        \t\t\t\t<key>AMParameterProperties</key>
        \t\t\t\t<dict>
        \t\t\t\t\t<key>COMMAND_STRING</key>
        \t\t\t\t\t<dict/>
        \t\t\t\t\t<key>CheckedForUserDefaultShell</key>
        \t\t\t\t\t<dict/>
        \t\t\t\t\t<key>inputMethod</key>
        \t\t\t\t\t<dict/>
        \t\t\t\t\t<key>shell</key>
        \t\t\t\t\t<dict/>
        \t\t\t\t\t<key>source</key>
        \t\t\t\t\t<dict/>
        \t\t\t\t</dict>
        \t\t\t\t<key>AMProvides</key>
        \t\t\t\t<dict>
        \t\t\t\t\t<key>Container</key>
        \t\t\t\t\t<string>List</string>
        \t\t\t\t\t<key>Types</key>
        \t\t\t\t\t<array>
        \t\t\t\t\t\t<string>com.apple.cocoa.string</string>
        \t\t\t\t\t</array>
        \t\t\t\t</dict>
        \t\t\t\t<key>ActionBundlePath</key>
        \t\t\t\t<string>/System/Library/Automator/Run Shell Script.action</string>
        \t\t\t\t<key>ActionName</key>
        \t\t\t\t<string>Run Shell Script</string>
        \t\t\t\t<key>ActionParameters</key>
        \t\t\t\t<dict>
        \t\t\t\t\t<key>COMMAND_STRING</key>
        \t\t\t\t\t<string>\(xmlEscape(shellCommand))</string>
        \t\t\t\t\t<key>CheckedForUserDefaultShell</key>
        \t\t\t\t\t<true/>
        \t\t\t\t\t<key>inputMethod</key>
        \t\t\t\t\t<integer>1</integer>
        \t\t\t\t\t<key>shell</key>
        \t\t\t\t\t<string>/bin/zsh</string>
        \t\t\t\t\t<key>source</key>
        \t\t\t\t\t<string></string>
        \t\t\t\t</dict>
        \t\t\t\t<key>BundleIdentifier</key>
        \t\t\t\t<string>com.apple.RunShellScript</string>
        \t\t\t\t<key>CFBundleVersion</key>
        \t\t\t\t<string>2.0.3</string>
        \t\t\t\t<key>CanShowSelectedItemsWhenRun</key>
        \t\t\t\t<false/>
        \t\t\t\t<key>CanShowWhenRun</key>
        \t\t\t\t<false/>
        \t\t\t\t<key>Category</key>
        \t\t\t\t<array>
        \t\t\t\t\t<string>AMCategoryUtilities</string>
        \t\t\t\t</array>
        \t\t\t\t<key>Class Name</key>
        \t\t\t\t<string>RunShellScriptAction</string>
        \t\t\t\t<key>InputUUID</key>
        \t\t\t\t<string>A1E472D0-89B5-4F31-9A2E-8B53C19F1101</string>
        \t\t\t\t<key>Keywords</key>
        \t\t\t\t<array>
        \t\t\t\t\t<string>Translate</string>
        \t\t\t\t\t<string>PDF</string>
        \t\t\t\t\t<string>Word</string>
        \t\t\t\t</array>
        \t\t\t\t<key>OutputUUID</key>
        \t\t\t\t<string>A1E472D0-89B5-4F31-9A2E-8B53C19F1102</string>
        \t\t\t\t<key>UUID</key>
        \t\t\t\t<string>A1E472D0-89B5-4F31-9A2E-8B53C19F1103</string>
        \t\t\t\t<key>UnlocalizedApplications</key>
        \t\t\t\t<array>
        \t\t\t\t\t<string>Automator</string>
        \t\t\t\t</array>
        \t\t\t\t<key>arguments</key>
        \t\t\t\t<dict>
        \t\t\t\t\t<key>0</key>
        \t\t\t\t\t<dict>
        \t\t\t\t\t\t<key>default value</key>
        \t\t\t\t\t\t<integer>1</integer>
        \t\t\t\t\t\t<key>name</key>
        \t\t\t\t\t\t<string>inputMethod</string>
        \t\t\t\t\t\t<key>required</key>
        \t\t\t\t\t\t<string>0</string>
        \t\t\t\t\t\t<key>type</key>
        \t\t\t\t\t\t<string>0</string>
        \t\t\t\t\t\t<key>uuid</key>
        \t\t\t\t\t\t<string>0</string>
        \t\t\t\t\t</dict>
        \t\t\t\t\t<key>1</key>
        \t\t\t\t\t<dict>
        \t\t\t\t\t\t<key>default value</key>
        \t\t\t\t\t\t<string></string>
        \t\t\t\t\t\t<key>name</key>
        \t\t\t\t\t\t<string>source</string>
        \t\t\t\t\t\t<key>required</key>
        \t\t\t\t\t\t<string>0</string>
        \t\t\t\t\t\t<key>type</key>
        \t\t\t\t\t\t<string>0</string>
        \t\t\t\t\t\t<key>uuid</key>
        \t\t\t\t\t\t<string>1</string>
        \t\t\t\t\t</dict>
        \t\t\t\t\t<key>2</key>
        \t\t\t\t\t<dict>
        \t\t\t\t\t\t<key>default value</key>
        \t\t\t\t\t\t<false/>
        \t\t\t\t\t\t<key>name</key>
        \t\t\t\t\t\t<string>CheckedForUserDefaultShell</string>
        \t\t\t\t\t\t<key>required</key>
        \t\t\t\t\t\t<string>0</string>
        \t\t\t\t\t\t<key>type</key>
        \t\t\t\t\t\t<string>0</string>
        \t\t\t\t\t\t<key>uuid</key>
        \t\t\t\t\t\t<string>2</string>
        \t\t\t\t\t</dict>
        \t\t\t\t\t<key>3</key>
        \t\t\t\t\t<dict>
        \t\t\t\t\t\t<key>default value</key>
        \t\t\t\t\t\t<string></string>
        \t\t\t\t\t\t<key>name</key>
        \t\t\t\t\t\t<string>COMMAND_STRING</string>
        \t\t\t\t\t\t<key>required</key>
        \t\t\t\t\t\t<string>0</string>
        \t\t\t\t\t\t<key>type</key>
        \t\t\t\t\t\t<string>0</string>
        \t\t\t\t\t\t<key>uuid</key>
        \t\t\t\t\t\t<string>3</string>
        \t\t\t\t\t</dict>
        \t\t\t\t\t<key>4</key>
        \t\t\t\t\t<dict>
        \t\t\t\t\t\t<key>default value</key>
        \t\t\t\t\t\t<string>/bin/zsh</string>
        \t\t\t\t\t\t<key>name</key>
        \t\t\t\t\t\t<string>shell</string>
        \t\t\t\t\t\t<key>required</key>
        \t\t\t\t\t\t<string>0</string>
        \t\t\t\t\t\t<key>type</key>
        \t\t\t\t\t\t<string>0</string>
        \t\t\t\t\t\t<key>uuid</key>
        \t\t\t\t\t\t<string>4</string>
        \t\t\t\t\t</dict>
        \t\t\t\t</dict>
        \t\t\t\t<key>conversionLabel</key>
        \t\t\t\t<integer>0</integer>
        \t\t\t\t<key>isViewVisible</key>
        \t\t\t\t<integer>1</integer>
        \t\t\t\t<key>location</key>
        \t\t\t\t<string>309.000000:305.000000</string>
        \t\t\t\t<key>nibPath</key>
        \t\t\t\t<string>/System/Library/Automator/Run Shell Script.action/Contents/Resources/Base.lproj/main.nib</string>
        \t\t\t</dict>
        \t\t\t<key>isViewVisible</key>
        \t\t\t<integer>1</integer>
        \t\t</dict>
        \t</array>
        \t<key>connectors</key>
        \t<dict/>
        \t<key>workflowMetaData</key>
        \t<dict>
        \t\t<key>applicationBundleID</key>
        \t\t<string>com.apple.finder</string>
        \t\t<key>applicationBundleIDsByPath</key>
        \t\t<dict>
        \t\t\t<key>/System/Library/CoreServices/Finder.app</key>
        \t\t\t<string>com.apple.finder</string>
        \t\t</dict>
        \t\t<key>applicationPath</key>
        \t\t<string>/System/Library/CoreServices/Finder.app</string>
        \t\t<key>applicationPaths</key>
        \t\t<array>
        \t\t\t<string>/System/Library/CoreServices/Finder.app</string>
        \t\t</array>
        \t\t<key>inputTypeIdentifier</key>
        \t\t<string>com.apple.Automator.fileSystemObject</string>
        \t\t<key>outputTypeIdentifier</key>
        \t\t<string>com.apple.Automator.nothing</string>
        \t\t<key>presentationMode</key>
        \t\t<integer>15</integer>
        \t\t<key>processesInput</key>
        \t\t<false/>
        \t\t<key>serviceApplicationBundleID</key>
        \t\t<string>com.apple.finder</string>
        \t\t<key>serviceApplicationPath</key>
        \t\t<string>/System/Library/CoreServices/Finder.app</string>
        \t\t<key>serviceInputTypeIdentifier</key>
        \t\t<string>com.apple.Automator.fileSystemObject</string>
        \t\t<key>serviceOutputTypeIdentifier</key>
        \t\t<string>com.apple.Automator.nothing</string>
        \t\t<key>serviceProcessesInput</key>
        \t\t<false/>
        \t\t<key>systemImageName</key>
        \t\t<string>NSActionTemplate</string>
        \t\t<key>useAutomaticInputType</key>
        \t\t<false/>
        \t\t<key>workflowTypeIdentifier</key>
        \t\t<string>com.apple.Automator.servicesMenu</string>
        \t</dict>
        </dict>
        </plist>
        """

        // Verify valid plist XML before writing
        guard let infoData = infoPlist.data(using: .utf8),
              let wflowData = documentWflow.data(using: .utf8) else {
            throw NSError(domain: "QuickActionInstaller", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to encode workflow XML."])
        }
        _ = try PropertyListSerialization.propertyList(from: infoData, options: [], format: nil)
        _ = try PropertyListSerialization.propertyList(from: wflowData, options: [], format: nil)

        try infoData.write(to: contentsDir.appendingPathComponent("Info.plist"), options: .atomic)
        try wflowData.write(to: contentsDir.appendingPathComponent("document.wflow"), options: .atomic)
        refreshServicesCache()
        return workflowURL
    }

    static func uninstall() throws {
        if FileManager.default.fileExists(atPath: workflowURL.path) {
            try FileManager.default.removeItem(at: workflowURL)
        }
        refreshServicesCache()
    }

    static func refreshServicesCache() {
        NSUpdateDynamicServices()
        for arg in ["-flush", "-update"] {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/System/Library/CoreServices/pbs")
            proc.arguments = [arg]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try? proc.run()
            proc.waitUntilExit()
        }
    }

    private static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
    }
}

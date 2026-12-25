#!/usr/bin/env python3
"""Probe the app's actual defaults getter under each local bundle identity.

The normal window fixtures run under a different bundle ID and use throwaway
preferences. Here a Mach-O Info.plist gives each probe the identity Launch
Services would use, without launching the UI or reading any preference keys.
"""
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile

products = Path(sys.argv[1]).resolve(strict=True)
preview = sys.argv[2]
base = "com.jotbloom.mengsheng.studio2"
if preview not in (base + ".polish", base + ".lab"):
    raise SystemExit("Expected the isolated preview identifier")
root = Path(__file__).resolve().parent.parent
delegate = (root / "JotBloom/App/AppDelegate.swift").read_text()
start = delegate.index("enum BloomInstall {")
end = delegate.index("\n}", start) + 2
source = "import AppKit\nimport Carbon.HIToolbox\nimport JotBloomCore\n" + delegate[start:end]
source += r'''
@main struct Probe {
    static func main() {
        let identifier = CommandLine.arguments[1]
        precondition(Bundle.main.bundleIdentifier == identifier)
        precondition(identifier != DataDirectoryResolver.bundleIdentifier && BloomInstall.isPreview)
        precondition(BloomInstall.workspace.rawValue == CommandLine.arguments[2])
        precondition(BloomInstall.previewShortcut.isValid && BloomInstall.previewShortcut != Shortcut.standard)
        precondition(BloomInstall.previewShortcut.label == (BloomInstall.workspace == .lab ? "⌃⌥⇧L" : BloomInstall.workspace == .polish ? "⌃⌥⇧M" : "⌃⌥M"))
#if JOTBLOOM_POLISH
        precondition(PanelPreferences().appearance == .dark && !PanelPreferences().usesDaylight)
        let _: () async throws -> Bool = PreviewWorkspace.polish.installExamplesIfNew
#endif
        let ownDomain = identifier == BloomInstall.workspace.rawValue
        precondition((BloomInstall.defaults === UserDefaults.standard) == ownDomain)
        print("Startup preferences passed for \(identifier)")
    }
}
'''

with tempfile.TemporaryDirectory(prefix="studio-identity-") as directory:
    work = Path(directory)
    swift = work / "Probe.swift"
    swift.write_text(source)
    debug = base + ".debug"
    for flags, identifier, expected in (
        (["JOTBLOOM_PREVIEW", "JOTBLOOM_POLISH"], base + ".polish", base + ".polish"),
        (["JOTBLOOM_PREVIEW", "JOTBLOOM_POLISH", "JOTBLOOM_LAB"], base + ".lab", base + ".lab"),
        (["JOTBLOOM_PREVIEW"], base, base),
        (["DEBUG"], debug, debug),
        (["DEBUG"], base + ".fixture", debug),
    ):
        plist = work / "Info.plist"
        plist.write_bytes(plistlib.dumps({"CFBundleIdentifier": identifier}))
        probe = work / identifier
        subprocess.run([
            "xcrun", "swiftc", "-parse-as-library", *(f"-D{flag}" for flag in flags),
            "-module-cache-path", str(work / "modules"),
            "-F", str(products), "-framework", "JotBloomCore",
            "-Xlinker", "-rpath", "-Xlinker", str(products),
            "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
            "-Xlinker", "__info_plist", "-Xlinker", str(plist),
            str(swift), "-o", str(probe),
        ], check=True)
        subprocess.run([str(probe), identifier, expected], check=True)

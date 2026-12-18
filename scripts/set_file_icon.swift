// Applies a custom Finder icon (ICNS) to a file/folder using AppKit, so the
// installer .dmg itself shows the Fledge brand logo in Finder.
// Usage: set_file_icon <icon.icns> <target-path>
import AppKit

let args = CommandLine.arguments
guard args.count >= 3, let icon = NSImage(contentsOfFile: args[1]) else {
    fputs("usage: set_file_icon <icon.icns> <target>\n", stderr)
    exit(2)
}
guard NSWorkspace.shared.setIcon(icon, forFile: args[2], options: []) else {
    fputs("failed to set custom icon on \(args[2])\n", stderr)
    exit(1)
}

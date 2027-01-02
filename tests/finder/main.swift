import Foundation

let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let location = FinderLocation(root: root)
let file = root.appendingPathComponent("英文 space.tar.gz", isDirectory: false)
let second = root.appendingPathComponent("b.md", isDirectory: false)
let background = FinderTarget(selection: false, selected: [file], container: root)!
let folder = FinderTarget(selection: true, selected: [root], container: nil)!
let batch = FinderTarget(selection: true, selected: [file, second], container: root)!
let mixed = FinderTarget(selection: true, selected: [file, root], container: root)!
precondition(background.urls == [root])
precondition(FinderTarget(selection: true, selected: [], container: root) == nil)
precondition(FinderTarget(selection: false, selected: [file], container: nil) == nil)
precondition(FinderAction.path.clipboard(batch.urls) == file.path + "\n" + second.path)
precondition(FinderAction.name.clipboard(batch.urls) == "英文 space.tar.gz\nb.md")
precondition(FinderAction.stem.clipboard(batch.urls) == "英文 space.tar\nb")
var config = FinderConfiguration()
precondition(Set(FinderAction.allCases.map { $0.label.icon }).count == FinderAction.allCases.count)
precondition(PGPAction.allCases.map(\.icon) == [.sign, .unlock, .verify])
precondition(ArchiveShortcut.zip.icon(grouped: true) == nil)
precondition(ArchiveShortcut.zip.icon(grouped: false) == .compress)
precondition(ArchiveShortcut.extract.icon(grouped: false) == .extract)
for grouped in [true, false] {
    precondition(ArchiveShortcut.autoExtract.icon(grouped: grouped) == .autoExtract)
    precondition(ArchiveShortcut.browse.icon(grouped: grouped) == .browse)
    precondition(ArchiveShortcut.encryptedZip.icon(grouped: grouped) == .lock)
    precondition(ArchiveShortcut.separateSevenZip.icon(grouped: grouped) == .separate)
    precondition(ArchiveShortcut.separateZipAndDelete.icon(grouped: grouped) == .trash)
}
for grouped in [false, true] {
    var menu = FinderConfiguration()
    menu.grouped = grouped
    menu.terminal = FinderApp.terminals.first { $0.name == "Ghostty" }!
    menu.editor = FinderApp.editors.first { $0.name == "Zed" }!
    let parent = grouped ? "Dog" : nil
    precondition(menu.highlightIcon(for: "Dog", parent: nil) == (grouped ? .dog : nil))
    precondition(menu.highlightIcon(for: "复制路径", parent: grouped ? nil : "Dog") == nil)
    precondition(menu.highlightIcon(for: "在终端中打开", parent: parent) == nil)
    for (title, icon) in [("在Ghostty中打开", FinderIcon.terminal), ("在Ghostty中打开所在目录", .terminal),
                          ("用 Zed 打开", .editor), ("复制当前目录路径", .path), ("复制路径", .path),
                          ("复制文件名", .name), ("复制文件夹名称", .name), ("复制文件名（不含扩展名）", .stem)] {
        precondition(menu.highlightIcon(for: title, parent: parent) == icon)
    }
    precondition(menu.highlightIcon(for: "纯文本  (.txt)", parent: "新建文件") == .template)
    precondition(menu.highlightIcon(for: "管理模板…", parent: "新建文件") == .manage)
    precondition(menu.highlightIcon(for: "管理模板…", parent: parent) == nil)
    var conflicting = menu
    conflicting.templates = [FinderTemplate(title: "管理模板…", filename: "README")]
    precondition(conflicting.highlightIcon(for: "管理模板…", parent: "新建文件") == nil)
    conflicting.templates[0].filename = "README.md"
    precondition(conflicting.highlightIcon(for: "管理模板…", parent: "新建文件") == .manage)
    precondition(conflicting.highlightIcon(for: "管理模板…  (.md)", parent: "新建文件") == .template)
    for operation in PGPAction.allCases {
        precondition(menu.highlightIcon(for: operation.title, parent: "OpenPGP") == operation.icon)
    }
    precondition(menu.highlightIcon(for: "隐藏所选项目", parent: "隐藏与取消隐藏") == nil)
    menu.disabled = [.name, .newFile, .pgp]
    precondition(menu.highlightIcon(for: "复制文件夹名称", parent: parent) == nil)
    precondition(menu.highlightIcon(for: "管理模板…", parent: "新建文件") == nil)
    precondition(menu.highlightIcon(for: PGPAction.verify.title, parent: "OpenPGP") == nil)
    precondition(menu.highlightIcon(for: "隐藏所选项目", parent: "隐藏与取消隐藏") == .hide)
    precondition(menu.highlightIcon(for: "取消隐藏", parent: "隐藏与取消隐藏") == .reveal)
    precondition(menu.highlightIcon(for: "计算哈希值", parent: parent) == .checksum)
    precondition(menu.highlightIcon(for: "SHA-256", parent: "计算哈希值") == nil)
    for nested in [true, false] {
        menu.archiveMenu.grouped = nested
        precondition(menu.highlightIcon(for: "压缩", parent: parent) == (nested ? .compress : nil))
        for shortcut in ArchiveShortcut.allCases {
            let section = shortcut.action.label.title
            let icon = menu.archiveMenu.disabled.contains(shortcut) ? nil : shortcut.icon(grouped: nested)
            precondition(menu.highlightIcon(for: shortcut.title, parent: nested ? section : parent) == icon)
            precondition(menu.highlightIcon(for: shortcut.title, parent: nested ? parent : section) == nil)
        }
    }
    menu.icons = false
    precondition(menu.highlightIcon(for: "Dog", parent: nil) == nil)
    precondition(menu.highlightIcon(for: "复制路径", parent: parent) == nil)
    precondition(menu.highlightIcon(for: "取消隐藏", parent: "隐藏与取消隐藏") == nil)
}
precondition(config.actions(for: background) == [.newFile, .terminal, .editor, .path])
precondition(config.actions(for: folder) == [.newFile, .terminal, .editor, .path, .name, .compress])
precondition(config.actions(for: batch) == [.editor, .path, .name, .stem, .compress, .pgp])
let archives = FinderTarget(selection: true, selected: [file, root.appendingPathComponent("vol.7Z.001")], container: nil)!
precondition(config.accepts(.init(operation: .archive(.autoExtract), target: archives)))
precondition(!config.accepts(.init(operation: .archive(.extract), target: batch)))
precondition(config.accepts(.init(operation: .archive(.browse), target: archives)))
precondition(!config.accepts(.init(operation: .archive(.browse), target: batch)))
precondition(config.archiveMenu.grouped)
precondition(config.archiveMenu.disabled == [.zipAndDelete, .sevenZipAndDelete, .separateZipAndDelete,
                                              .separateSevenZipAndDelete, .extractAndDelete])
for shortcut in ArchiveShortcut.allCases {
    let request = FinderRequest(operation: .archive(shortcut), target: archives)
    let decoded = try JSONDecoder().decode(FinderRequest.self, from: JSONEncoder().encode(request))
    precondition(decoded.operation == request.operation)
    precondition(config.accepts(decoded) == !shortcut.deletesSources)
    config.archiveMenu.disabled.insert(shortcut)
    precondition(!config.accepts(decoded))
    config.archiveMenu.disabled.remove(shortcut)
    precondition(config.accepts(decoded))
    precondition(config.accepts(.init(operation: decoded.operation, target: mixed)) == (shortcut.action == .compress))
    precondition(!config.accepts(.init(operation: decoded.operation, target: background)))
}
config.archiveMenu.disabled = Set(config.archiveMenu.shortcuts(for: .extract))
precondition(!config.actions(for: archives).contains(.extract))
config.archiveMenu = ArchiveMenu()
config.archiveMenu.grouped = false
config.archiveMenu.order.reverse()
config.archiveMenu.disabled.insert(.zip)
precondition(config.archiveMenu.shortcuts(for: .extract) == [.extract, .autoExtract, .browse])
precondition(!config.accepts(.init(operation: .archive(.zip), target: mixed)))
config.archiveMenu.disabled.remove(.zip)
precondition(config.accepts(.init(operation: .archive(.zip), target: mixed)))
precondition(!config.accepts(.init(operation: .archive(.zip), target: background)))
precondition(!config.accepts(.init(operation: .pgp(.protect), target: mixed)))
precondition(!config.accepts(.init(operation: .pgp(.decrypt), target: batch)))
let asc = FinderTarget(selection: true, selected: [root.appendingPathComponent("sign.ASC")], container: nil)!
precondition(config.accepts(.init(operation: .pgp(.verify), target: asc)))
precondition(config.accepts(.init(operation: .pgp(.decrypt), target: asc)))
config.disabled = [.pgp, .extract]
precondition(!config.accepts(.init(operation: .pgp(.protect), target: batch)))
precondition(!config.accepts(.init(operation: .archive(.autoExtract), target: archives)))
config.disabled = [.editor]
config.grouped = true
config.icons = false
config.order.reverse()
precondition(config.actions(for: batch) == [.pgp, .compress, .visibility, .checksum, .stem, .name, .path])
precondition(config.actions(for: mixed) == [.compress, .visibility, .name, .path])
try location.save(config)
let reloaded = try location.load()
precondition(reloaded.order == config.order && reloaded.grouped && !reloaded.icons)
precondition(reloaded.templates == config.templates && reloaded.disabled == config.disabled)
precondition(reloaded.archiveMenu == config.archiveMenu)
precondition(!config.accepts(.init(operation: .editor, target: folder)))
precondition(!config.accepts(.init(operation: .hidden(true), target: background)))
precondition(!config.accepts(.init(operation: .digest(.md5), target: folder)))
precondition(!config.accepts(.init(operation: .create(UUID()), target: folder)))
let request = FinderRequest(operation: .create(config.templates[0].id), target: background)
let decoded = try JSONDecoder().decode(FinderRequest.self, from: JSONEncoder().encode(request))
precondition(config.accepts(decoded))
for name in ["", "  ", ".", "..", "/tmp/x", "../a", "a\0b"] {
    precondition(!FinderTemplate(title: "test", filename: name).valid)
}
let blank = try FinderFiles.create(config.templates[0], in: root, location: location)
let another = try FinderFiles.create(config.templates[0], in: root, location: location)
precondition(another.lastPathComponent == "未命名 2.txt")
let text = FinderTemplate(title: "脚本", filename: "demo.py")
config = try location.saveTemplate(text, replacing: nil, text: "abc", source: nil, in: config)
let template = config.templates.last!
let created = try FinderFiles.create(template, in: root, location: location)
let extra = try FinderFiles.create(template, in: root, location: location)
precondition(extra.lastPathComponent == "demo 2.py")
do {
    _ = try FinderFiles.rename(created, to: blank.lastPathComponent)
    fatalError("rename overwrote an existing file")
} catch {}
let contents = try Data(contentsOf: blank)
precondition(contents.isEmpty)
let renamed = try FinderFiles.rename(created, to: "new name.txt")
let hashes: [FinderDigest: String] = [
    .md5: "900150983cd24fb0d6963f7d28e17f72",
    .sha1: "a9993e364706816aba3e25717850c26c9cd0d89d",
    .sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
    .sha512: "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"
]
for (algorithm, expected) in hashes {
    let actual = try FinderFiles.digest(algorithm, of: renamed)
    precondition(actual == expected)
}
for hidden in [true, false] {
    try FinderFiles.setHidden(hidden, at: renamed)
    var result = stat()
    precondition(lstat(renamed.path, &result) == 0)
    precondition((result.st_flags & UInt32(UF_HIDDEN) != 0) == hidden)
}
let original = Data([255, 0, 22, 43])
try original.write(to: file)
let imported = FinderTemplate(title: "二进制", filename: "sample.bin", content: .imported)
config = try location.saveTemplate(imported, replacing: template.id, text: "", source: file, in: config)
try FileManager.default.removeItem(at: file)
let copy = try FinderFiles.create(config.templates.last!, in: root, location: location)
let copied = try Data(contentsOf: copy)
precondition(copied == original && !FileManager.default.fileExists(atPath: location.contentURL(template.id).path))
precondition(!config.accepts(.init(operation: .create(template.id), target: folder)))

// A second listener must not replace a live socket. Exercise the signed
// request/receipt protocol against this harness's own designated requirement.
let executable = URL(fileURLWithPath: CommandLine.arguments[0])
let received = DispatchSemaphore(value: 0)
let service = try FinderListener(location: location, plugin: executable) { incoming in
    if incoming.operation == request.operation { received.signal() }
}
try withExtendedLifetime(service) {
    do {
        _ = try FinderListener(location: location, plugin: executable) { _ in }
        fatalError("replaced active listener")
    } catch {}
    let wrongHost = try FinderChannel.designatedRequirement(at: URL(fileURLWithPath: "/usr/bin/true"))
    do {
        try FinderChannel.submit(request, location: location, host: wrongHost)
        fatalError("accepted a mismatched host")
    } catch let error as FinderError {
        precondition(error.localizedDescription.contains("无法验证 Dog 的签名"))
    }
    let host = try FinderChannel.designatedRequirement(at: executable)
    try FinderChannel.submit(request, location: location, host: host)
    precondition(received.wait(timeout: .now() + 1) == .success)
}
print("Finder tests passed")

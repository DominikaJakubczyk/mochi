import Cocoa
import CoreWLAN
import FlutterMacOS
import Darwin

class MainFlutterWindow: NSWindow {
  private var saveChannel: FlutterMethodChannel?
  private var saveFolder: URL?
  private var folderScopeStarted = false
  private var extraFolders: [String: URL] = [:]

  override func awakeFromNib() {
    let controller = FlutterViewController()
    let oldFrame = frame
    contentViewController = controller
    setFrame(oldFrame, display: true)
    RegisterGeneratedPlugins(registry: controller)

    saveChannel = FlutterMethodChannel(
      name: "dev.mochi/transfer",
      binaryMessenger: controller.engine.binaryMessenger
    )
    saveChannel?.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterError(code: "WINDOW_CLOSED", message: nil, details: nil))
        return
      }
      switch call.method {
      case "deviceName":
        result(Host.current().localizedName ?? ProcessInfo.processInfo.hostName)
      case "networkDetails":
        result(["ssid": CWWiFiClient.shared().interface()?.ssid() ?? ""])
      case "cloneStageFile":
        guard let args = call.arguments as? [String: String],
              let source = args["source"], let target = args["target"] else {
          result(false)
          return
        }
        result(clonefile(source, target, 0) == 0)
      case "getSaveFolder":
        result(self.restoreFolder())
      case "clearSaveFolder":
        if self.folderScopeStarted { self.saveFolder?.stopAccessingSecurityScopedResource() }
        self.folderScopeStarted = false
        self.saveFolder = nil
        UserDefaults.standard.removeObject(forKey: "mochi.saveFolderBookmark")
        result(nil)
      case "pickSaveFolder":
        let requestSpecific = (call.arguments as? [String: Any])?["requestSpecific"] as? Bool ?? false
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.canCreateDirectories = true
        picker.allowsMultipleSelection = false
        picker.prompt = "Zapisz tutaj"
        picker.beginSheetModal(for: self) { response in
          guard response == .OK, let url = picker.url else {
            result(nil)
            return
          }
          let bookmark = (try? url.bookmarkData(
            options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil
          )) ?? (try? url.bookmarkData(
            options: [], includingResourceValuesForKeys: nil, relativeTo: nil
          ))
          guard let data = bookmark else {
            result(FlutterError(code: "FOLDER_ACCESS", message: "Nie można zapamiętać folderu", details: nil))
            return
          }
          if requestSpecific {
            self.rememberFolder(url, bookmark: data)
          } else {
            if self.folderScopeStarted { self.saveFolder?.stopAccessingSecurityScopedResource() }
            self.saveFolder = url
            self.folderScopeStarted = url.startAccessingSecurityScopedResource()
            UserDefaults.standard.set(data, forKey: "mochi.saveFolderBookmark")
          }
          result(url.path)
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    _ = restoreFolder()
    restoreExtraFolders()
    super.awakeFromNib()
  }

  deinit {
    if folderScopeStarted { saveFolder?.stopAccessingSecurityScopedResource() }
    for folder in extraFolders.values { folder.stopAccessingSecurityScopedResource() }
  }

  private func rememberFolder(_ url: URL, bookmark: Data) {
    if extraFolders[url.path] == nil {
      _ = url.startAccessingSecurityScopedResource()
      extraFolders[url.path] = url
    }
    var bookmarks = UserDefaults.standard.dictionary(forKey: "mochi.folderBookmarks") as? [String: Data] ?? [:]
    bookmarks[url.path] = bookmark
    UserDefaults.standard.set(bookmarks, forKey: "mochi.folderBookmarks")
  }

  private func restoreExtraFolders() {
    let bookmarks = UserDefaults.standard.dictionary(forKey: "mochi.folderBookmarks") as? [String: Data] ?? [:]
    for (path, data) in bookmarks where extraFolders[path] == nil {
      do {
        var stale = false
        let url: URL
        if let scoped = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope],
                                 relativeTo: nil, bookmarkDataIsStale: &stale) {
          url = scoped
        } else {
          url = try URL(resolvingBookmarkData: data, options: [],
                        relativeTo: nil, bookmarkDataIsStale: &stale)
        }
        _ = url.startAccessingSecurityScopedResource()
        extraFolders[path] = url
        if stale, let updated = (try? url.bookmarkData(options: [.withSecurityScope],
          includingResourceValuesForKeys: nil, relativeTo: nil)) ??
          (try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)) {
          rememberFolder(url, bookmark: updated)
        }
      } catch {}
    }
  }

  private func restoreFolder() -> String? {
    if let folder = saveFolder {
      return folder.path
    }
    guard let data = UserDefaults.standard.data(forKey: "mochi.saveFolderBookmark") else {
      return nil
    }
    do {
      var stale = false
      let url: URL
      if let scoped = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope],
                               relativeTo: nil, bookmarkDataIsStale: &stale) {
        url = scoped
      } else {
        url = try URL(resolvingBookmarkData: data, options: [],
                      relativeTo: nil, bookmarkDataIsStale: &stale)
      }
      saveFolder = url
      folderScopeStarted = url.startAccessingSecurityScopedResource()
      if stale, let updated = (try? url.bookmarkData(options: [.withSecurityScope],
        includingResourceValuesForKeys: nil, relativeTo: nil)) ??
        (try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)) {
        UserDefaults.standard.set(updated, forKey: "mochi.saveFolderBookmark")
      }
      return url.path
    } catch {
      return nil
    }
  }
}

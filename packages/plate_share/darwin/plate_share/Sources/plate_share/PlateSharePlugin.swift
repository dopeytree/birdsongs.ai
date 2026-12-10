// Shares or saves a PNG of the Flutter plate, encodes WAV clips to AAC (.m4a),
// and exposes iCloud Drive ubiquity container paths on iOS and macOS.

#if os(iOS)
import Flutter
import UIKit
#elseif os(macOS)
import FlutterMacOS
import AppKit
#endif
import AVFoundation
import Photos
import UserNotifications

public class PlateSharePlugin: NSObject, FlutterPlugin, UNUserNotificationCenterDelegate {
  private static var sharedDelegate: PlateSharePlugin?
  private var channel: FlutterMethodChannel?
  private var pendingNotificationSci: String?

  private var supportsNotifications: Bool {
    Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
  }

  public static func register(with registrar: FlutterPluginRegistrar) {
    #if os(iOS)
    let messenger = registrar.messenger()
    #else
    let messenger = registrar.messenger
    #endif
    let channel = FlutterMethodChannel(
      name: "uk.co.edstone.birdsong/plate_share", binaryMessenger: messenger)
    let instance = PlateSharePlugin()
    instance.channel = channel
    if instance.supportsNotifications {
      let center = UNUserNotificationCenter.current()
      if center.delegate == nil {
        sharedDelegate = instance
        center.delegate = instance
      }
    }
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  public func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    if #available(iOS 14.0, macOS 11.0, *) {
      completionHandler([.banner, .list, .sound])
    } else {
      completionHandler([.alert, .sound])
    }
  }

  public func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let sci = (response.notification.request.content.userInfo["sci"] as? String ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if !sci.isEmpty {
      pendingNotificationSci = sci
      DispatchQueue.main.async {
        self.channel?.invokeMethod("onNotificationTap", arguments: ["sci": sci]) { res in
          if !(res is FlutterError),
             (res as? NSObject) !== (FlutterMethodNotImplemented as? NSObject),
             self.pendingNotificationSci == sci {
            self.pendingNotificationSci = nil
          }
        }
      }
    }
    completionHandler()
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    let png = (args["png"] as? FlutterStandardTypedData)?.data
    if call.method == "save" {
      DispatchQueue.main.async { self.save(png: png, result: result) }
      return
    }
    if call.method == "encodeAac" {
      guard let inputPath = args["inputPath"] as? String,
            let outputPath = args["outputPath"] as? String else {
        result(false)
        return
      }
      let bitrate = (args["bitrate"] as? Int) ?? 128000
      DispatchQueue.global(qos: .utility).async {
        self.encodeAac(inputPath: inputPath, outputPath: outputPath, bitrate: bitrate) { ok in
          DispatchQueue.main.async { result(ok) }
        }
      }
      return
    }
    if call.method == "decodePcm" {
      guard let inputPath = args["inputPath"] as? String else {
        result(nil)
        return
      }
      let sampleRate = (args["sampleRate"] as? Int) ?? 48000
      DispatchQueue.global(qos: .userInitiated).async {
        let data = self.decodePcm(inputPath: inputPath, sampleRate: sampleRate)
        DispatchQueue.main.async {
          if let data = data {
            result(FlutterStandardTypedData(bytes: data))
          } else {
            result(nil)
          }
        }
      }
      return
    }
    if call.method == "icloudContainerPath" {
      let containerId = args["containerId"] as? String
      DispatchQueue.global(qos: .utility).async {
        let url = FileManager.default.url(forUbiquityContainerIdentifier: containerId)
        guard let docs = url?.appendingPathComponent("Documents") else {
          DispatchQueue.main.async { result(nil) }
          return
        }
        try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        DispatchQueue.main.async { result(docs.path) }
      }
      return
    }
    if call.method == "icloudStartDownload" {
      guard let path = args["path"] as? String else {
        result(false)
        return
      }
      DispatchQueue.global(qos: .utility).async {
        let url = URL(fileURLWithPath: path)
        do {
          try FileManager.default.startDownloadingUbiquitousItem(at: url)
          DispatchQueue.main.async { result(true) }
        } catch {
          let name = url.lastPathComponent
          if name.hasPrefix("."), name.hasSuffix(".icloud"), name.count > 8 {
            let clean = String(name.dropFirst().dropLast(7))
            let realUrl = url.deletingLastPathComponent().appendingPathComponent(clean)
            if (try? FileManager.default.startDownloadingUbiquitousItem(at: realUrl)) != nil {
              DispatchQueue.main.async { result(true) }
              return
            }
          }
          DispatchQueue.main.async { result(false) }
        }
      }
      return
    }
    if call.method == "icloudRefreshContainer" {
      let containerId = args["containerId"] as? String
      self.icloudRefreshContainer(containerId: containerId, result: result)
      return
    }
    if call.method == "requestNotificationPermission" {
      self.requestNotificationPermission(result: result)
      return
    }
    if call.method == "showNotification" {
      guard let title = args["title"] as? String,
            let body = args["body"] as? String else {
        result(false)
        return
      }
      let id = args["id"] as? String
      let sci = args["sci"] as? String
      self.showNotification(title: title, body: body, id: id, sci: sci, result: result)
      return
    }
    if call.method == "consumePendingNotification" {
      let sci = pendingNotificationSci
      pendingNotificationSci = nil
      result(sci)
      return
    }
    if call.method == "shareText" {
      guard let text = args["text"] as? String else {
        result(false)
        return
      }
      let anchor = CGRect(
        x: (args["x"] as? Double) ?? 0, y: (args["y"] as? Double) ?? 0,
        width: (args["w"] as? Double) ?? 1, height: (args["h"] as? Double) ?? 1)
      DispatchQueue.main.async { self.shareText(text: text, anchor: anchor, result: result) }
      return
    }
    if call.method == "shareFile" {
      guard let path = args["path"] as? String else {
        result(false)
        return
      }
      let anchor = CGRect(
        x: (args["x"] as? Double) ?? 0, y: (args["y"] as? Double) ?? 0,
        width: (args["w"] as? Double) ?? 1, height: (args["h"] as? Double) ?? 1)
      DispatchQueue.main.async { self.shareFile(path: path, anchor: anchor, result: result) }
      return
    }
    guard call.method == "share" else {
      result(FlutterMethodNotImplemented)
      return
    }
    let text = args["text"] as? String
    let anchor = CGRect(
      x: (args["x"] as? Double) ?? 0, y: (args["y"] as? Double) ?? 0,
      width: (args["w"] as? Double) ?? 1, height: (args["h"] as? Double) ?? 1)
    DispatchQueue.main.async { self.share(text: text, anchor: anchor, png: png, result: result) }
  }

  /// Decodes any AVFoundation-supported audio file (.m4a, .wav, .mp3) into mono
  /// 16-bit little-endian PCM bytes at `sampleRate` Hz using AVAudioFile +
  /// AVAudioConverter (handles any input sample rate or channel layout cleanly).
  private func decodePcm(inputPath: String, sampleRate: Int) -> Data? {
    let url = URL(fileURLWithPath: inputPath)
    do {
      let file = try AVAudioFile(forReading: url)
      let inFormat = file.processingFormat
      guard let outFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: Double(sampleRate),
        channels: 1,
        interleaved: true
      ) else { return nil }
      guard let converter = AVAudioConverter(from: inFormat, to: outFormat) else { return nil }

      let inChunk: AVAudioFrameCount = 8192
      guard let inBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: inChunk) else { return nil }
      let ratio = Double(sampleRate) / max(1.0, inFormat.sampleRate)
      let outCap = AVAudioFrameCount(ceil(Double(inChunk) * ratio) + 1024)
      guard let outBuf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: outCap) else { return nil }

      var pcm = Data()
      var eof = false
      while !eof {
        var convError: NSError?
        outBuf.frameLength = 0
        let status = converter.convert(to: outBuf, error: &convError) { _, outStatus in
          if eof {
            outStatus.pointee = .endOfStream
            return nil
          }
          do {
            inBuf.frameLength = 0
            try file.read(into: inBuf, frameCount: inChunk)
            if inBuf.frameLength == 0 {
              eof = true
              outStatus.pointee = .endOfStream
              return nil
            }
            outStatus.pointee = .haveData
            return inBuf
          } catch {
            eof = true
            outStatus.pointee = .endOfStream
            return nil
          }
        }
        if status == .error || convError != nil { break }
        let frames = Int(outBuf.frameLength)
        if frames > 0, let ch = outBuf.int16ChannelData {
          pcm.append(UnsafeBufferPointer(start: ch[0], count: frames))
        }
        if status == .endOfStream { break }
      }
      return pcm.isEmpty ? nil : pcm
    } catch {
      return nil
    }
  }

  /// Encodes a WAV file into an AAC (.m4a) file using AVAssetReader + AVAssetWriter.
  private func encodeAac(inputPath: String, outputPath: String, bitrate: Int, done: @escaping (Bool) -> Void) {
    let inputUrl = URL(fileURLWithPath: inputPath)
    let outputUrl = URL(fileURLWithPath: outputPath)
    let tmpUrl = outputUrl.deletingLastPathComponent()
      .appendingPathComponent(".\(outputUrl.lastPathComponent).tmp.m4a")
    try? FileManager.default.removeItem(at: tmpUrl)
    let asset = AVURLAsset(url: inputUrl)
    guard let track = asset.tracks(withMediaType: .audio).first else {
      done(false)
      return
    }
    var sampleRate: Double = 48000
    var channels: Int = 1
    if let desc = track.formatDescriptions.first {
      let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc as! CMAudioFormatDescription)?.pointee
      if let asbd = asbd {
        if asbd.mSampleRate > 0 { sampleRate = asbd.mSampleRate }
        if asbd.mChannelsPerFrame > 0 { channels = Int(asbd.mChannelsPerFrame) }
      }
    }
    do {
      let reader = try AVAssetReader(asset: asset)
      let readerSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
      ]
      let readerOut = AVAssetReaderTrackOutput(track: track, outputSettings: readerSettings)
      readerOut.alwaysCopiesSampleData = false
      guard reader.canAdd(readerOut) else { done(false); return }
      reader.add(readerOut)

      let writer = try AVAssetWriter(outputURL: tmpUrl, fileType: .m4a)
      let writerSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVEncoderBitRateKey: bitrate,
        AVSampleRateKey: sampleRate,
        AVNumberOfChannelsKey: channels,
      ]
      let writerIn = AVAssetWriterInput(mediaType: .audio, outputSettings: writerSettings)
      writerIn.expectsMediaDataInRealTime = false
      guard writer.canAdd(writerIn) else { done(false); return }
      writer.add(writerIn)

      guard reader.startReading() else {
        try? FileManager.default.removeItem(at: tmpUrl)
        done(false)
        return
      }
      guard writer.startWriting() else {
        reader.cancelReading()
        try? FileManager.default.removeItem(at: tmpUrl)
        done(false)
        return
      }
      writer.startSession(atSourceTime: .zero)

      let queue = DispatchQueue(label: "uk.co.edstone.birdsong.aac")
      var finished = false
      let complete: (Bool) -> Void = { ok in
        if !ok {
          try? FileManager.default.removeItem(at: tmpUrl)
        }
        done(ok)
      }
      // Explicitly retain `asset` and `reader` across the async pull loop:
      // AVAssetReaderTrackOutput does not retain its AVAssetReader, so letting
      // `reader` deallocate when encodeAac returns makes copyNextSampleBuffer()
      // throw an NSInternalInconsistencyException (SIGABRT).
      writerIn.requestMediaDataWhenReady(on: queue) { [asset, reader, readerOut, writer, writerIn] in
        _ = asset
        if finished { return }
        while writerIn.isReadyForMoreMediaData {
          if reader.status != .reading || writer.status != .writing {
            finished = true
            if reader.status == .reading { reader.cancelReading() }
            writerIn.markAsFinished()
            writer.finishWriting {
              if writer.status == .completed && reader.status == .completed {
                do {
                  try? FileManager.default.removeItem(at: outputUrl)
                  try FileManager.default.moveItem(at: tmpUrl, to: outputUrl)
                  complete(true)
                } catch {
                  complete(false)
                }
              } else {
                complete(false)
              }
            }
            return
          }
          if let buf = readerOut.copyNextSampleBuffer() {
            if !writerIn.append(buf) {
              finished = true
              reader.cancelReading()
              writerIn.markAsFinished()
              writer.cancelWriting()
              complete(false)
              return
            }
          } else {
            finished = true
            writerIn.markAsFinished()
            writer.finishWriting {
              if writer.status == .completed && reader.status == .completed {
                do {
                  try? FileManager.default.removeItem(at: outputUrl)
                  try FileManager.default.moveItem(at: tmpUrl, to: outputUrl)
                  complete(true)
                } catch {
                  complete(false)
                }
              } else {
                complete(false)
              }
            }
            return
          }
        }
      }
    } catch {
      try? FileManager.default.removeItem(at: tmpUrl)
      done(false)
    }
  }

  private func requestNotificationPermission(result: @escaping FlutterResult) {
    guard supportsNotifications else {
      NSLog("[PlateShare] Notifications unavailable: not running from a bundled .app")
      result(false)
      return
    }
    let center = UNUserNotificationCenter.current()
    if center.delegate == nil {
      Self.sharedDelegate = self
      center.delegate = self
    }
    center.requestAuthorization(options: [.alert, .sound]) { granted, error in
      if let error = error {
        NSLog("[PlateShare] requestAuthorization error: \(error.localizedDescription)")
      }
      DispatchQueue.main.async { result(granted) }
    }
  }

  private func showNotification(
    title: String,
    body: String,
    id: String?,
    sci: String?,
    result: @escaping FlutterResult
  ) {
    guard supportsNotifications else {
      NSLog("[PlateShare] showNotification skipped: not running from a bundled .app")
      result(false)
      return
    }
    let center = UNUserNotificationCenter.current()
    if center.delegate == nil {
      Self.sharedDelegate = self
      center.delegate = self
    }
    let schedule = {
      let content = UNMutableNotificationContent()
      content.title = title
      content.body = body
      content.sound = .default
      if let sci = sci?.trimmingCharacters(in: .whitespacesAndNewlines), !sci.isEmpty {
        content.userInfo = ["sci": sci]
      }
      let identifier = (id?.isEmpty == false ? id! : nil) ?? UUID().uuidString
      let req = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
      center.add(req) { error in
        if let error = error {
          NSLog("[PlateShare] showNotification add error: \(error.localizedDescription)")
        }
        DispatchQueue.main.async { result(error == nil) }
      }
    }
    center.getNotificationSettings { settings in
      var allowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
      #if os(iOS)
      if #available(iOS 14.0, *) {
        allowed = allowed || settings.authorizationStatus == .ephemeral
      }
      #endif
      if allowed {
        if settings.alertSetting == .disabled {
          NSLog("[PlateShare] Notifications authorized but alert/banner style is disabled in System Settings")
        }
        schedule()
      } else if settings.authorizationStatus == .notDetermined {
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
          if let error = error {
            NSLog("[PlateShare] requestAuthorization error: \(error.localizedDescription)")
          }
          if granted {
            schedule()
          } else {
            NSLog("[PlateShare] Notification permission was not granted")
            DispatchQueue.main.async { result(false) }
          }
        }
      } else {
        NSLog("[PlateShare] Notification authorizationStatus=\(settings.authorizationStatus.rawValue) (denied/blocked in System Settings)")
        DispatchQueue.main.async { result(false) }
      }
    }
  }

  private func pngFile(_ data: Data?) -> URL? {
    guard let data = data else { return nil }
    let stamp = Int(Date().timeIntervalSince1970)
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("Birdsong-\(stamp).png")
    do {
      try data.write(to: url, options: .atomic)
      return url
    } catch {
      return nil
    }
  }

  /// Adds the plate's picture to Photos (add-only access).
  private func save(png: Data?, result: @escaping FlutterResult) {
    guard let url = pngFile(png) else {
      result("failed")
      return
    }
    let add = {
      PHPhotoLibrary.shared().performChanges({
        PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url)
      }) { ok, _ in DispatchQueue.main.async { result(ok ? "saved" : "failed") } }
    }
    if #available(iOS 14, macOS 11, *) {
      PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
        if status == .authorized || status == .limited {
          add()
        } else {
          DispatchQueue.main.async { result("denied") }
        }
      }
    } else {
      PHPhotoLibrary.requestAuthorization { status in
        if status == .authorized { add() } else { DispatchQueue.main.async { result("denied") } }
      }
    }
  }

  #if os(iOS)

  private func keyWindow() -> UIWindow? {
    let windows = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
    return windows.first { $0.isKeyWindow } ?? windows.first
  }

  private func share(text: String?, anchor: CGRect, png: Data?, result: @escaping FlutterResult) {
    guard let window = keyWindow(), let url = pngFile(png) else {
      result(false)
      return
    }
    var items: [Any] = [url]
    if let text = text { items.append(text) }
    let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
    if let pop = sheet.popoverPresentationController {
      pop.sourceView = window
      pop.sourceRect = anchor
    }
    var top = window.rootViewController
    while let next = top?.presentedViewController { top = next }
    top?.present(sheet, animated: true)
    result(true)
  }

  private func shareText(text: String, anchor: CGRect, result: @escaping FlutterResult) {
    guard let window = keyWindow() else {
      result(false)
      return
    }
    let sheet = UIActivityViewController(activityItems: [text], applicationActivities: nil)
    if let pop = sheet.popoverPresentationController {
      pop.sourceView = window
      pop.sourceRect = anchor
    }
    var top = window.rootViewController
    while let next = top?.presentedViewController { top = next }
    top?.present(sheet, animated: true)
    result(true)
  }

  private func shareFile(path: String, anchor: CGRect, result: @escaping FlutterResult) {
    guard let window = keyWindow(),
      FileManager.default.fileExists(atPath: path)
    else {
      result(false)
      return
    }
    let url = URL(fileURLWithPath: path)
    let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
    if let pop = sheet.popoverPresentationController {
      pop.sourceView = window
      pop.sourceRect = anchor
    }
    var top = window.rootViewController
    while let next = top?.presentedViewController { top = next }
    top?.present(sheet, animated: true)
    result(true)
  }

  #elseif os(macOS)

  private func share(text: String?, anchor: CGRect, png: Data?, result: @escaping FlutterResult) {
    guard let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first,
      let view = window.contentView,
      let url = pngFile(png)
    else {
      result(false)
      return
    }
    var items: [Any] = [url]
    if let text = text { items.append(text) }
    let picker = NSSharingServicePicker(items: items)
    // Flutter gives the button from the top left; AppKit may count from
    // the bottom.
    var rect = anchor
    if !view.isFlipped { rect.origin.y = view.bounds.height - anchor.maxY }
    picker.show(relativeTo: rect, of: view, preferredEdge: .minY)
    result(true)
  }

  private func shareText(text: String, anchor: CGRect, result: @escaping FlutterResult) {
    guard let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first,
      let view = window.contentView
    else {
      result(false)
      return
    }
    let picker = NSSharingServicePicker(items: [text])
    var rect = anchor
    if !view.isFlipped { rect.origin.y = view.bounds.height - anchor.maxY }
    picker.show(relativeTo: rect, of: view, preferredEdge: .minY)
    result(true)
  }

  private func shareFile(path: String, anchor: CGRect, result: @escaping FlutterResult) {
    guard let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first,
      let view = window.contentView,
      FileManager.default.fileExists(atPath: path)
    else {
      result(false)
      return
    }
    let url = URL(fileURLWithPath: path)
    let picker = NSSharingServicePicker(items: [url])
    var rect = anchor
    if !view.isFlipped { rect.origin.y = view.bounds.height - anchor.maxY }
    picker.show(relativeTo: rect, of: view, preferredEdge: .minY)
    result(true)
  }

  #endif

  private func icloudRefreshContainer(containerId: String?, result: @escaping FlutterResult) {
    DispatchQueue.global(qos: .utility).async {
      guard let root = FileManager.default.url(forUbiquityContainerIdentifier: containerId) else {
        DispatchQueue.main.async { result(["discovered": 0, "pending": 0]) }
        return
      }
      let docs = root.appendingPathComponent("Documents")
      try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)

      DispatchQueue.main.async {
        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        query.predicate = NSPredicate(format: "%K LIKE '*'", NSMetadataItemFSNameKey)

        var finished = false
        var token: NSObjectProtocol?
        let finish: () -> Void = {
          guard !finished else { return }
          finished = true
          query.stop()
          if let t = token {
            NotificationCenter.default.removeObserver(t)
            token = nil
          }

          var discovered = 0
          var pendingUrls: [URL] = []
          let items = (query.results as? [NSMetadataItem]) ?? []
          let conflictPattern = try? NSRegularExpression(pattern: #" \d+(?:\.[^./\\]+)?$"#)

          for item in items {
            guard let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL else { continue }
            let name = url.lastPathComponent
            if name.isEmpty || name == ".DS_Store" || name.hasSuffix(".pending") || name.hasSuffix(".tmp") {
              continue
            }
            if let rx = conflictPattern,
               rx.firstMatch(in: name, range: NSRange(name.startIndex..<name.endIndex, in: name)) != nil {
              continue
            }
            discovered += 1
            let dlStatus = item.value(forAttribute: NSMetadataUbiquitousItemDownloadingStatusKey) as? String
            if dlStatus != nil && dlStatus != NSMetadataUbiquitousItemDownloadingStatusCurrent {
              pendingUrls.append(url)
            }
          }

          let pendingCount = pendingUrls.count
          DispatchQueue.global(qos: .utility).async {
            for folderName in ["sessions", "preferences"] {
              let dirUrl = docs.appendingPathComponent(folderName)
              try? FileManager.default.startDownloadingUbiquitousItem(at: dirUrl)
            }
            for url in pendingUrls {
              try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            }
            DispatchQueue.main.async {
              result(["discovered": discovered, "pending": pendingCount])
            }
          }
        }

        token = NotificationCenter.default.addObserver(
          forName: .NSMetadataQueryDidFinishGathering,
          object: query,
          queue: .main
        ) { _ in
          finish()
        }

        if !query.start() {
          finish()
          return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
          finish()
        }
      }
    }
  }
}

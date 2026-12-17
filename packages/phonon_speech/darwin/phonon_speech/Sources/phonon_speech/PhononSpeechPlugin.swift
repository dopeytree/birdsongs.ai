#if os(iOS)
import Flutter
#elseif os(macOS)
import FlutterMacOS
#endif
import AVFoundation
import Foundation
import Speech
import Synchronization
#if arch(arm64)
import PhononTTS
#endif
#if canImport(FoundationModels)
import FoundationModels
#endif

private struct SendableChannel: @unchecked Sendable {
  let channel: FlutterMethodChannel

  func invoke(_ method: String, arguments: Any?) {
    DispatchQueue.main.async {
      channel.invokeMethod(method, arguments: arguments)
    }
  }
}

private struct SendableResult: @unchecked Sendable {
  let reply: FlutterResult

  func send(_ value: Any?) {
    DispatchQueue.main.async {
      reply(value)
    }
  }
}

private final class UtteranceTracker: @unchecked Sendable {
  let requestId: Int
  let channel: SendableChannel
  let pendingBuffers = Atomic<Int>(0)
  let streamDone = Atomic<Bool>(false)
  let cancelled = Atomic<Bool>(false)
  private let finished = Atomic<Bool>(false)

  init(requestId: Int, channel: SendableChannel) {
    self.requestId = requestId
    self.channel = channel
  }

  func markBufferScheduled() {
    pendingBuffers.add(1, ordering: .relaxed)
  }

  func markBufferPlayed() {
    let remaining = pendingBuffers.subtract(1, ordering: .acquiringAndReleasing).newValue
    if remaining <= 0 && streamDone.load(ordering: .acquiring) {
      finish(error: nil)
    }
  }

  func markStreamFinished(cancelled: Bool, error: String?) {
    if cancelled {
      self.cancelled.store(true, ordering: .releasing)
    }
    streamDone.store(true, ordering: .releasing)
    if cancelled || error != nil || pendingBuffers.load(ordering: .acquiring) <= 0 {
      finish(error: error)
    }
  }

  func cancelNow() {
    cancelled.store(true, ordering: .releasing)
    streamDone.store(true, ordering: .releasing)
    finish(error: nil)
  }

  private func finish(error: String?) {
    let (exchanged, _) = finished.compareExchange(
      expected: false,
      desired: true,
      ordering: .acquiringAndReleasing
    )
    guard exchanged else { return }
    var args: [String: Any] = [
      "requestId": requestId,
      "cancelled": cancelled.load(ordering: .acquiring),
    ]
    if let error {
      args["error"] = error
    }
    channel.invoke("onSpeakDone", arguments: args)
  }
}

#if arch(arm64)
private actor SpeechCoordinator {
  private var phonon: Phonon?
  private var loadedDir: String?
  private var activeTask: Task<Void, Never>?
  private var activeTracker: UtteranceTracker?
  private var speakGeneration: UInt64 = 0
  private var engine: AVAudioEngine?
  private var playerNode: AVAudioPlayerNode?
  private let format = AVAudioFormat(
    standardFormatWithSampleRate: Phonon.sampleRate,
    channels: 1
  )!

  func load(
    modelDir: String,
    voice: String?,
    language: String,
    computeUnit: String,
    temperature: Float
  ) async throws -> (voices: [String], voice: String) {
    let url = URL(fileURLWithPath: modelDir, isDirectory: true)
    let unit: ComputeUnit = computeUnit == "cpu" ? .cpu : .neuralEngine
    let lang = Language(rawValue: language) ?? .english

    let instance: Phonon
    if let existing = phonon, loadedDir == modelDir {
      instance = existing
    } else {
      await stop()
      let loaded = try await Phonon.load(models: url, language: lang, computeUnit: unit)
      phonon = loaded
      loadedDir = modelDir
      instance = loaded
    }

    if instance.language != lang {
      try await instance.setLanguage(lang)
    }
    if let voice, !voice.isEmpty {
      if instance.voices.contains(voice) {
        if instance.voice != voice {
          try await instance.setVoice(voice)
        }
      } else if let first = instance.voices.first, instance.voice != first {
        try await instance.setVoice(first)
      }
    }
    try await instance.setTemperature(temperature)
    return (instance.voices, instance.voice)
  }

  func speak(
    text: String,
    requestId: Int,
    voice: String?,
    temperature: Float?,
    channel: SendableChannel
  ) async throws {
    guard let instance = phonon else {
      throw PhononError(description: "Phonon model is not loaded.")
    }

    await stop()
    speakGeneration &+= 1
    let gen = speakGeneration

    if let voice, !voice.isEmpty, instance.voices.contains(voice), instance.voice != voice {
      try await instance.setVoice(voice)
      guard gen == speakGeneration else { return }
    }
    if let temperature {
      try await instance.setTemperature(temperature)
      guard gen == speakGeneration else { return }
    }

    let node = try ensureAudioEngineRunning()
    let tracker = UtteranceTracker(requestId: requestId, channel: channel)
    activeTracker = tracker

    let fmt = format
    activeTask = Task {
      do {
        try await instance.speak(text) { samples in
          if tracker.cancelled.load(ordering: .acquiring) || Task.isCancelled {
            return
          }
          guard !samples.isEmpty,
                let buf = AVAudioPCMBuffer(
                  pcmFormat: fmt,
                  frameCapacity: AVAudioFrameCount(samples.count)
                )
          else { return }
          buf.frameLength = AVAudioFrameCount(samples.count)
          samples.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress, let dst = buf.floatChannelData?[0] else { return }
            dst.update(from: base, count: samples.count)
          }
          tracker.markBufferScheduled()
          node.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { _ in
            tracker.markBufferPlayed()
          }
        }
        tracker.markStreamFinished(cancelled: Task.isCancelled, error: nil)
      } catch is CancellationError {
        tracker.markStreamFinished(cancelled: true, error: nil)
      } catch {
        tracker.markStreamFinished(cancelled: Task.isCancelled, error: error.localizedDescription)
      }
    }
  }

  func stop() async {
    speakGeneration &+= 1
    activeTracker?.cancelNow()
    activeTracker = nil
    activeTask?.cancel()
    activeTask = nil
    if let node = playerNode {
      node.stop()
      if engine?.isRunning == true {
        node.play()
      }
    }
  }

  func dispose() async {
    await stop()
    playerNode = nil
    engine?.stop()
    engine = nil
    phonon = nil
    loadedDir = nil
  }

  private func ensureAudioEngineRunning() throws -> AVAudioPlayerNode {
    #if os(iOS)
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(
      .playAndRecord,
      options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP]
    )
    try session.setActive(true)
    #endif

    if let engine, let playerNode {
      if !engine.isRunning {
        try engine.start()
      }
      if !playerNode.isPlaying {
        playerNode.play()
      }
      return playerNode
    }

    let engine = AVAudioEngine()
    let node = AVAudioPlayerNode()
    engine.attach(node)
    engine.connect(node, to: engine.mainMixerNode, format: format)
    try engine.start()
    node.play()
    self.engine = engine
    self.playerNode = node
    return node
  }
}
#endif

#if canImport(FoundationModels)
@available(iOS 26.0, macOS 26.0, *)
private func fmCanGenerateReply() -> Bool {
  if case .available = SystemLanguageModel.default.availability {
    return true
  }
  return false
}

@available(iOS 26.0, macOS 26.0, *)
private func fmGenerateReply(systemPrompt: String, prompt: String) async throws -> String {
  let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: systemPrompt)
  let response = try await session.respond(to: prompt)
  return response.content
}
#endif

private final class SpeechRecognizerController: NSObject, @unchecked Sendable {
  private let channel: SendableChannel
  private let lock = NSLock()
  private var audioEngine: AVAudioEngine?
  private var recognizer: SFSpeechRecognizer?
  private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
  private var recognitionTask: SFSpeechRecognitionTask?
  private var isStopping = false
  private var tapInstalled = false
  private var startToken: UInt64 = 0

  init(channel: SendableChannel) {
    self.channel = channel
    super.init()
  }

  deinit {
    stopListening()
  }

  func startListening(
    localeId: String,
    contextualStrings: [String] = [],
    completion: @escaping @Sendable (Result<Void, Error>) -> Void
  ) {
    stopListening()
    lock.lock()
    startToken &+= 1
    let token = startToken
    lock.unlock()
    requestSpeechAndMicPermissions { [weak self] granted, errMessage in
      guard let self else {
        completion(.failure(NSError(
          domain: "PhononSpeechSTT",
          code: 5,
          userInfo: [NSLocalizedDescriptionKey: "Speech controller was deallocated."]
        )))
        return
      }
      guard granted else {
        completion(.failure(NSError(
          domain: "PhononSpeechSTT",
          code: 1,
          userInfo: [NSLocalizedDescriptionKey: errMessage ?? "Speech recognition or microphone permission was denied."]
        )))
        return
      }
      DispatchQueue.main.async {
        self.lock.lock()
        let stillCurrent = (self.startToken == token)
        self.lock.unlock()
        guard stillCurrent else {
          completion(.success(()))
          return
        }
        do {
          try self.beginSession(localeId: localeId, contextualStrings: contextualStrings)
          completion(.success(()))
        } catch {
          self.stopListening()
          completion(.failure(error))
        }
      }
    }
  }

  func stopListening() {
    lock.lock()
    isStopping = true
    startToken &+= 1
    let engine = audioEngine
    let hadTap = tapInstalled
    let request = recognitionRequest
    let task = recognitionTask
    tapInstalled = false
    audioEngine = nil
    recognitionRequest = nil
    recognitionTask = nil
    recognizer = nil
    lock.unlock()

    if let engine {
      if hadTap {
        engine.inputNode.removeTap(onBus: 0)
      }
      if engine.isRunning {
        engine.stop()
      }
    }
    request?.endAudio()
    task?.cancel()
  }

  private func beginSession(localeId: String, contextualStrings: [String]) throws {
    let rec = SFSpeechRecognizer(locale: Locale(identifier: localeId)) ?? SFSpeechRecognizer()
    guard let rec, rec.isAvailable else {
      throw NSError(
        domain: "PhononSpeechSTT",
        code: 2,
        userInfo: [NSLocalizedDescriptionKey: "Speech recogniser is unavailable right now."]
      )
    }

    #if os(iOS)
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(
      .playAndRecord,
      mode: .measurement,
      options: [.defaultToSpeaker, .allowBluetoothA2DP]
    )
    try session.setActive(true)
    #endif

    let request = SFSpeechAudioBufferRecognitionRequest()
    request.shouldReportPartialResults = true
    if !contextualStrings.isEmpty {
      request.contextualStrings = contextualStrings
    }
    guard rec.supportsOnDeviceRecognition else {
      throw NSError(
        domain: "PhononSpeechSTT",
        code: 4,
        userInfo: [NSLocalizedDescriptionKey: "On-device speech recognition is unavailable for this language."]
      )
    }
    request.requiresOnDeviceRecognition = true

    let engine = AVAudioEngine()
    let inputNode = engine.inputNode
    let format = inputNode.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else {
      throw NSError(
        domain: "PhononSpeechSTT",
        code: 3,
        userInfo: [NSLocalizedDescriptionKey: "No active microphone input format is available."]
      )
    }

    inputNode.removeTap(onBus: 0)
    inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
      request.append(buffer)
    }
    engine.prepare()
    try engine.start()

    lock.lock()
    isStopping = false
    self.recognizer = rec
    self.recognitionRequest = request
    self.audioEngine = engine
    self.tapInstalled = true
    lock.unlock()

    let task = rec.recognitionTask(with: request) { [weak self] result, error in
      guard let self else { return }
      self.lock.lock()
      let stopping = self.isStopping
      self.lock.unlock()

      if let result {
        self.channel.invoke("onTranscript", arguments: [
          "text": result.bestTranscription.formattedString,
          "isFinal": result.isFinal,
        ])
        if result.isFinal {
          self.stopListening()
        }
      }
      if let error {
        if !stopping {
          self.channel.invoke("onListenError", arguments: [
            "message": error.localizedDescription,
          ])
        }
        self.stopListening()
      }
    }

    lock.lock()
    self.recognitionTask = task
    lock.unlock()
  }

  private func requestSpeechAndMicPermissions(
    completion: @escaping @Sendable (Bool, String?) -> Void
  ) {
    SFSpeechRecognizer.requestAuthorization { status in
      guard status == .authorized else {
        completion(false, "Speech recognition permission is required to ask questions by voice.")
        return
      }
      #if os(iOS)
      AVAudioSession.sharedInstance().requestRecordPermission { granted in
        completion(granted, granted ? nil : "Microphone permission is required to ask questions by voice.")
      }
      #elseif os(macOS)
      switch AVCaptureDevice.authorizationStatus(for: .audio) {
      case .authorized:
        completion(true, nil)
      case .notDetermined:
        AVCaptureDevice.requestAccess(for: .audio) { granted in
          completion(granted, granted ? nil : "Microphone permission is required to ask questions by voice.")
        }
      default:
        completion(false, "Microphone permission is required in System Settings to ask questions by voice.")
      }
      #else
      completion(true, nil)
      #endif
    }
  }
}

public final class PhononSpeechPlugin: NSObject, FlutterPlugin, @unchecked Sendable {
  private let channel: SendableChannel
  #if arch(arm64)
  private let coordinator = SpeechCoordinator()
  #endif
  private let speechRecognizer: SpeechRecognizerController

  init(channel: FlutterMethodChannel) {
    let sendable = SendableChannel(channel: channel)
    self.channel = sendable
    self.speechRecognizer = SpeechRecognizerController(channel: sendable)
    super.init()
  }

  public static func register(with registrar: FlutterPluginRegistrar) {
    #if os(iOS)
    let messenger = registrar.messenger()
    #else
    let messenger = registrar.messenger
    #endif
    let channel = FlutterMethodChannel(
      name: "uk.co.edstone.birdsong/phonon_speech",
      binaryMessenger: messenger
    )
    let instance = PhononSpeechPlugin(channel: channel)
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let reply = SendableResult(reply: result)
    let args = call.arguments as? [String: Any] ?? [:]

    switch call.method {
    case "isSupported":
      #if arch(arm64)
      reply.send(true)
      #else
      reply.send(false)
      #endif

    case "needsCompiling":
      #if arch(arm64)
      guard let modelDir = args["modelDir"] as? String else {
        reply.send(false)
        return
      }
      let url = URL(fileURLWithPath: modelDir, isDirectory: true)
      reply.send(Phonon.needsCompiling(url))
      #else
      reply.send(false)
      #endif

    case "load":
      #if arch(arm64)
      guard let modelDir = args["modelDir"] as? String else {
        reply.send(FlutterError(code: "bad_args", message: "modelDir is required", details: nil))
        return
      }
      let voice = args["voice"] as? String
      let language = (args["language"] as? String) ?? "en"
      let computeUnit = (args["computeUnit"] as? String) ?? "ane"
      let temperature = Float((args["temperature"] as? Double) ?? 0.3)
      let coordinator = self.coordinator
      Task {
        do {
          let info = try await coordinator.load(
            modelDir: modelDir,
            voice: voice,
            language: language,
            computeUnit: computeUnit,
            temperature: temperature
          )
          reply.send([
            "voices": info.voices,
            "voice": info.voice,
          ])
        } catch {
          reply.send(
            FlutterError(code: "load_failed", message: error.localizedDescription, details: nil)
          )
        }
      }
      #else
      reply.send(
        FlutterError(code: "unsupported", message: "Phonon requires Apple Silicon (arm64).", details: nil)
      )
      #endif

    case "speak":
      #if arch(arm64)
      guard let text = args["text"] as? String,
            let requestId = args["requestId"] as? Int else {
        reply.send(FlutterError(code: "bad_args", message: "text and requestId are required", details: nil))
        return
      }
      let voice = args["voice"] as? String
      let temperature = (args["temperature"] as? Double).map { Float($0) }
      let coordinator = self.coordinator
      let ch = self.channel
      Task {
        do {
          try await coordinator.speak(
            text: text,
            requestId: requestId,
            voice: voice,
            temperature: temperature,
            channel: ch
          )
          reply.send(true)
        } catch {
          reply.send(
            FlutterError(code: "speak_failed", message: error.localizedDescription, details: nil)
          )
        }
      }
      #else
      reply.send(false)
      #endif

    case "stop":
      #if arch(arm64)
      let coordinator = self.coordinator
      Task {
        await coordinator.stop()
        reply.send(true)
      }
      #else
      reply.send(true)
      #endif

    case "dispose":
      speechRecognizer.stopListening()
      #if arch(arm64)
      let coordinator = self.coordinator
      Task {
        await coordinator.dispose()
        reply.send(true)
      }
      #else
      reply.send(true)
      #endif

    case "startListening":
      let locale = (args["locale"] as? String) ?? "en-GB"
      let hints = (args["contextualStrings"] as? [String]) ?? []
      speechRecognizer.startListening(localeId: locale, contextualStrings: hints) { outcome in
        switch outcome {
        case .success:
          reply.send(true)
        case .failure(let err):
          reply.send(FlutterError(code: "stt_failed", message: err.localizedDescription, details: nil))
        }
      }

    case "stopListening":
      speechRecognizer.stopListening()
      reply.send(true)

    case "canGenerateReply":
      #if canImport(FoundationModels)
      if #available(iOS 26.0, macOS 26.0, *) {
        reply.send(fmCanGenerateReply())
        return
      }
      #endif
      reply.send(false)

    case "generateReply":
      #if canImport(FoundationModels)
      if #available(iOS 26.0, macOS 26.0, *) {
        guard let systemPrompt = args["systemPrompt"] as? String,
              let prompt = args["prompt"] as? String else {
          reply.send(FlutterError(code: "bad_args", message: "systemPrompt and prompt are required", details: nil))
          return
        }
        Task {
          do {
            let text = try await fmGenerateReply(systemPrompt: systemPrompt, prompt: prompt)
            reply.send(text)
          } catch {
            reply.send(FlutterError(code: "llm_failed", message: error.localizedDescription, details: nil))
          }
        }
        return
      }
      #endif
      reply.send(FlutterError(code: "unsupported", message: "Apple Foundation Models requires iOS 26 or macOS 26+.", details: nil))

    default:
      result(FlutterMethodNotImplemented)
    }
  }
}

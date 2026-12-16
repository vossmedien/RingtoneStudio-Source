@preconcurrency import AVFoundation
import AudioToolbox
import Foundation
import RingtoneStudioCore

public enum ExportVerifier {
  public static func verify(
    url: URL,
    expectedMaximumDuration: TimeInterval,
    expectedSampleRate: Double,
    expectedBitRate: Int,
    expectedChannelCount: Int = 2
  ) async throws -> ExportVerification {
    do {
      return try await verifyContent(
        url: url,
        expectedMaximumDuration: expectedMaximumDuration,
        expectedSampleRate: expectedSampleRate,
        expectedBitRate: expectedBitRate,
        expectedChannelCount: expectedChannelCount
      )
    } catch let error as ExportError {
      throw error
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      throw ExportError.verificationFailed(
        "Die Ausgabedatei oder ihre Metadaten sind beschädigt und konnten nicht vollständig geprüft werden."
      )
    }
  }

  private static func verifyContent(
    url: URL,
    expectedMaximumDuration: TimeInterval,
    expectedSampleRate: Double,
    expectedBitRate: Int,
    expectedChannelCount: Int
  ) async throws -> ExportVerification {
    try Task.checkCancellation()
    let durationTolerance: TimeInterval = 0.12
    let asset = AVURLAsset(url: url)
    let playable = try await asset.load(.isPlayable)
    let duration = try await asset.load(.duration).seconds
    let tracks = try await asset.loadTracks(withMediaType: .audio)
    guard playable, duration.isFinite, duration > 0,
      abs(duration - expectedMaximumDuration) <= durationTolerance,
      duration <= TimeSelection.maximumDuration + durationTolerance,
      let track = tracks.first
    else {
      throw ExportError.verificationFailed(
        "Dauer oder Abspielbarkeit ist ungültig (erwartet \(expectedMaximumDuration) s, erhalten \(duration) s)."
      )
    }

    let descriptions = try await track.load(.formatDescriptions)
    guard let description = descriptions.first,
      let basic = CMAudioFormatDescriptionGetStreamBasicDescription(description)
    else {
      throw ExportError.verificationFailed("Die Audioformatbeschreibung fehlt.")
    }
    guard basic.pointee.mFormatID == kAudioFormatMPEG4AAC else {
      throw ExportError.verificationFailed("Der Codec ist nicht AAC-LC.")
    }
    guard try audioObjectType(url: url) == 2 else {
      throw ExportError.verificationFailed("Das AAC-Profil ist nicht AAC-LC.")
    }
    guard abs(basic.pointee.mSampleRate - expectedSampleRate) < 1 else {
      throw ExportError.verificationFailed(
        "Die Abtastrate ist nicht \(Int(expectedSampleRate)) Hz.")
    }
    guard Int(basic.pointee.mChannelsPerFrame) == expectedChannelCount else {
      throw ExportError.verificationFailed(
        "Die Kanalzahl ist nicht \(expectedChannelCount).")
    }
    let bitRate = Int((try await track.load(.estimatedDataRate)).rounded())
    let bitRateTolerance = max(8_000, expectedBitRate / 20)
    guard abs(bitRate - expectedBitRate) <= bitRateTolerance else {
      throw ExportError.verificationFailed(
        "Die Bitrate ist nicht \(expectedBitRate / 1_000) kbit/s.")
    }

    let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
    guard values.isRegularFile == true, let size = values.fileSize, size > 0 else {
      throw ExportError.verificationFailed("Die Ausgabedatei ist leer.")
    }

    let decoded = try fullyDecode(url: url)
    guard decoded.frameCount > 0,
      abs(decoded.sampleRate - expectedSampleRate) < 1,
      decoded.channelCount == expectedChannelCount,
      abs(decoded.duration - duration) <= durationTolerance,
      abs(decoded.duration - expectedMaximumDuration) <= durationTolerance
    else {
      throw ExportError.verificationFailed(
        "Die Ausgabedatei wurde nicht vollständig im erwarteten Profil decodiert.")
    }

    return ExportVerification(
      url: url,
      duration: duration,
      formatDescription: "AAC-LC / MPEG-4",
      sampleRate: basic.pointee.mSampleRate,
      channelCount: Int(basic.pointee.mChannelsPerFrame),
      bitRate: bitRate,
      fileSize: Int64(size),
      isPlayable: playable
    )
  }

  private static func fullyDecode(url: URL) throws -> (
    frameCount: AVAudioFramePosition,
    sampleRate: Double,
    channelCount: Int,
    duration: TimeInterval
  ) {
    do {
      let file = try AVAudioFile(forReading: url)
      let format = file.processingFormat
      guard format.sampleRate > 0, format.channelCount > 0,
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_384)
      else {
        throw ExportError.verificationFailed("Das Decoderformat ist ungültig.")
      }

      var decodedFrames: AVAudioFramePosition = 0
      while file.framePosition < file.length {
        try Task.checkCancellation()
        let positionBeforeRead = file.framePosition
        buffer.frameLength = 0
        try file.read(into: buffer, frameCount: buffer.frameCapacity)
        guard buffer.frameLength > 0, file.framePosition > positionBeforeRead else {
          throw ExportError.verificationFailed(
            "Der Decoder hat die Datei nicht vollständig gelesen.")
        }
        decodedFrames += AVAudioFramePosition(buffer.frameLength)
      }
      return (
        frameCount: decodedFrames,
        sampleRate: format.sampleRate,
        channelCount: Int(format.channelCount),
        duration: Double(decodedFrames) / format.sampleRate
      )
    } catch let error as ExportError {
      throw error
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      throw ExportError.verificationFailed("Die Ausgabedatei lässt sich nicht decodieren.")
    }
  }

  /// MPEG-4 stores the AAC profile in the AudioSpecificConfig (decoder-specific descriptor).
  /// Object type 2 is AAC Low Complexity.
  private static func audioObjectType(url: URL) throws -> UInt8 {
    var audioFile: AudioFileID?
    let openStatus = AudioFileOpenURL(
      url as CFURL,
      .readPermission,
      0,
      &audioFile
    )
    guard openStatus == noErr, let audioFile else {
      throw ExportError.verificationFailed("Das AAC-Profil konnte nicht gelesen werden.")
    }
    defer { AudioFileClose(audioFile) }

    var byteCount: UInt32 = 0
    var writable: UInt32 = 0
    guard AudioFileGetPropertyInfo(
      audioFile,
      kAudioFilePropertyMagicCookieData,
      &byteCount,
      &writable
    ) == noErr, byteCount > 0
    else {
      throw ExportError.verificationFailed("Die AAC-Codec-Konfiguration fehlt.")
    }

    var cookie = Data(count: Int(byteCount))
    let readStatus = cookie.withUnsafeMutableBytes { bytes in
      AudioFileGetProperty(
        audioFile,
        kAudioFilePropertyMagicCookieData,
        &byteCount,
        bytes.baseAddress!
      )
    }
    guard readStatus == noErr else {
      throw ExportError.verificationFailed("Die AAC-Codec-Konfiguration ist ungültig.")
    }

    let bytes = [UInt8](cookie)
    if let descriptorOffset = decoderSpecificDescriptorOffset(in: bytes) {
      return audioObjectType(fromAudioSpecificConfig: bytes[descriptorOffset...])
    }
    return audioObjectType(fromAudioSpecificConfig: bytes[...])
  }

  private static func decoderSpecificDescriptorOffset(in bytes: [UInt8]) -> Int? {
    guard bytes.count >= 3 else { return nil }
    for tagIndex in bytes.indices where bytes[tagIndex] == 0x05 {
      var length = 0
      var index = tagIndex + 1
      var lengthByteCount = 0
      while index < bytes.count, lengthByteCount < 4 {
        let byte = bytes[index]
        length = (length << 7) | Int(byte & 0x7F)
        index += 1
        lengthByteCount += 1
        if byte & 0x80 == 0 { break }
      }
      if length > 0, index < bytes.count, index + length <= bytes.count {
        let objectType = bytes[index] >> 3
        if objectType > 0, objectType <= 31 { return index }
      }
    }
    return nil
  }

  private static func audioObjectType(
    fromAudioSpecificConfig bytes: ArraySlice<UInt8>
  ) -> UInt8 {
    guard let first = bytes.first else { return 0 }
    let objectType = first >> 3
    guard objectType == 31, bytes.count >= 2 else { return objectType }
    let secondIndex = bytes.index(after: bytes.startIndex)
    return 32 + ((first & 0x07) << 3) + (bytes[secondIndex] >> 5)
  }
}

@preconcurrency import AVFoundation
import Accelerate
import Foundation
import RingtoneStudioCore

final class PCMBufferBox: @unchecked Sendable {
  let buffer: AVAudioPCMBuffer

  init(buffer: AVAudioPCMBuffer) {
    self.buffer = buffer
  }
}

final class PCMBufferPool: @unchecked Sendable {
  private let lock = NSLock()
  private var available: [PCMBufferBox]

  init?(format: AVAudioFormat, frameCapacity: AVAudioFrameCount, count: Int) {
    var buffers: [PCMBufferBox] = []
    buffers.reserveCapacity(count)
    for _ in 0..<count {
      guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCapacity) else {
        return nil
      }
      buffers.append(PCMBufferBox(buffer: buffer))
    }
    available = buffers
  }

  func checkout() -> PCMBufferBox? {
    lock.lock()
    defer { lock.unlock() }
    return available.popLast()
  }

  func recycle(_ box: PCMBufferBox) {
    box.buffer.frameLength = 0
    lock.lock()
    available.append(box)
    lock.unlock()
  }
}

enum AudioBufferUtilities {
  static func copy(_ source: AVAudioPCMBuffer, into destination: AVAudioPCMBuffer) -> Bool {
    guard destination.frameCapacity >= source.frameLength else { return false }
    destination.frameLength = source.frameLength

    let sourceList = UnsafeMutableAudioBufferListPointer(source.mutableAudioBufferList)
    let destinationList = UnsafeMutableAudioBufferListPointer(destination.mutableAudioBufferList)
    guard sourceList.count == destinationList.count else { return false }
    for index in 0..<sourceList.count {
      guard let sourceData = sourceList[index].mData,
        let destinationData = destinationList[index].mData
      else { return false }
      let byteCount = min(sourceList[index].mDataByteSize, destinationList[index].mDataByteSize)
      memcpy(destinationData, sourceData, Int(byteCount))
      destinationList[index].mDataByteSize = byteCount
    }
    return true
  }

  static func levelSample(from buffer: AVAudioPCMBuffer) -> WaveformSample {
    guard let channels = buffer.floatChannelData else {
      return WaveformSample(peak: 0, rms: 0)
    }
    let frameCount = Int(buffer.frameLength)
    let channelCount = Int(buffer.format.channelCount)
    guard frameCount > 0, channelCount > 0 else {
      return WaveformSample(peak: 0, rms: 0)
    }

    var peak: Float = 0
    var squares: Float = 0
    for channel in 0..<channelCount {
      var channelPeak: Float = 0
      var channelSquares: Float = 0
      vDSP_maxmgv(channels[channel], 1, &channelPeak, vDSP_Length(frameCount))
      vDSP_svesq(channels[channel], 1, &channelSquares, vDSP_Length(frameCount))
      peak = max(peak, channelPeak)
      squares += channelSquares
    }
    let rms = sqrt(squares / Float(frameCount * channelCount))
    return WaveformSample(peak: peak, rms: rms)
  }
}

import Foundation
import Testing
@testable import MP3CutterCore

@Suite struct LameEncoderTests {
    @Test(arguments: [44100, 48000, 22050, 11025])
    func roundTrip(sampleRate: Int) throws {
        let frames = sampleRate * 2
        let samples = TestSupport.signal(frames: frames, channels: 2)
        let bytes = try TestSupport.encode(samples, sampleRate: sampleRate, quality: .vbr(0))
        let directory = try TestSupport.makeDirectory()
        defer { TestSupport.remove(directory) }
        let url = try TestSupport.write(bytes, name: "t.mp3", in: directory)

        let index = try MP3StreamIndex.scan(Data(bytes))
        #expect(index.sampleRate == sampleRate)
        #expect(index.samplesPerFrame == (sampleRate >= 32000 ? 1152 : 576))
        #expect(index.vbrHeader?.encoderDelay == 576)
        // Sum of frame lengths must account for every byte of the stream.
        let headerLength = index.vbrHeaderRange?.count ?? 0
        #expect(index.id3v2Length + headerLength + index.audioByteCount == bytes.count)

        let decoded = try TestSupport.decode(url)
        #expect(decoded.count == 2)
        let seconds = Double(decoded[0].count) / Double(sampleRate)
        #expect(abs(seconds - 2) < 0.1)

        // After an initial offset (encoder delay) the waveform is the original.
        let alignment = TestSupport.bestAlignment(probe: decoded[0], reference: samples[0], range: -1500...1500)
        #expect(alignment != nil)
        #expect(alignment!.error < 0.05)
    }

    @Test func headerCarriesValidCrcs() throws {
        let samples = TestSupport.signal(frames: 44100, channels: 2)
        let bytes = try TestSupport.encode(samples, sampleRate: 44100, quality: .cbr(128))
        let data = Data(bytes)
        let index = try MP3StreamIndex.scan(data)
        let header = Array(index.bytes[index.vbrHeaderRange!])
        let layout = try #require(XingHeader.layout(of: header))

        // The tag CRC covers everything from the frame sync up to the CRC itself.
        let stored = Int(header[layout.lameTagOffset + 34]) << 8 | Int(header[layout.lameTagOffset + 35])
        let computed = Int(CRC16.checksum(header[0..<(layout.lameTagOffset + 34)]))
        #expect(stored == computed)

        // The music CRC covers the audio frames that follow the header frame.
        let musicStart = index.vbrHeaderRange!.upperBound
        let music = data.subdata(in: musicStart..<(musicStart + index.audioByteCount))
        let musicStored = Int(header[layout.lameTagOffset + 32]) << 8 | Int(header[layout.lameTagOffset + 33])
        #expect(musicStored == Int(CRC16.checksum(music)))
    }

    @Test func generatesHeaderFrame() throws {
        let frame = try HeaderTemplateFactory.generate(sampleRate: 44100, channels: 2, constantBitrate: nil)
        let vbrLayout = try #require(XingHeader.layout(of: frame))
        #expect(frame[vbrLayout.tagOffset] == 0x58) // "Xing" for VBR
        let cbr = try HeaderTemplateFactory.generate(sampleRate: 44100, channels: 2, constantBitrate: 192)
        let cbrLayout = try #require(XingHeader.layout(of: cbr))
        #expect(cbr[cbrLayout.tagOffset] == 0x49) // "Info" for CBR
    }

    @Test func constantBitrateStream() throws {
        let samples = TestSupport.signal(frames: 44100, channels: 1)
        let bytes = try TestSupport.encode(samples, sampleRate: 44100, quality: .cbr(64))
        let index = try MP3StreamIndex.scan(Data(bytes))
        #expect(index.isConstantBitrate)
        #expect(index.bitrates.first == 64)
        let expectedLength = 144 * 64 * 1000 / 44100
        #expect(Set(index.lengths.map { Int($0) }).isSubset(of: [expectedLength, expectedLength + 1]))
    }
}

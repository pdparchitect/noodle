// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import UWP
import WindowsFoundation
import WinSDK
import WinSDK.WIC
import WinUI

/// Decode the Hub's bytes directly into the card's bitmap. No file URL, disk read or WinUI URI cache.
@MainActor enum ScreenPicture {
    static func image(_ data: Data) -> WinUI.Image? {
        guard !data.isEmpty, let length = DWORD(exactly: data.count) else { return nil }
        return data.withUnsafeBytes { bytes -> WinUI.Image? in
            var clsid = CLSID_WICImagingFactory, iid = IID_IWICImagingFactory
            var object: UnsafeMutableRawPointer?
            guard CoCreateInstance(&clsid, nil, DWORD(CLSCTX_INPROC_SERVER.rawValue), &iid, &object) >= 0,
                  let factory = object?.assumingMemoryBound(to: IWICImagingFactory.self) else { return nil }
            defer { _ = factory.pointee.lpVtbl.pointee.Release(factory) }
            var input: UnsafeMutablePointer<IWICStream>?
            guard factory.pointee.lpVtbl.pointee.CreateStream(factory, &input) >= 0, let input else { return nil }
            defer { _ = input.pointee.lpVtbl.pointee.Release(input) }
            // WIC accepts writable streams. This decoder only reads, and all objects die inside withUnsafeBytes.
            let memory = UnsafeMutablePointer(mutating: bytes.bindMemory(to: UInt8.self).baseAddress)
            let stream = UnsafeMutablePointer<IStream>(OpaquePointer(input))
            var decoder: UnsafeMutablePointer<IWICBitmapDecoder>?
            guard input.pointee.lpVtbl.pointee.InitializeFromMemory(input, memory, length) >= 0,
                  factory.pointee.lpVtbl.pointee.CreateDecoderFromStream(factory, stream, nil, WICDecodeMetadataCacheOnDemand, &decoder) >= 0,
                  let decoder else { return nil }
            defer { _ = decoder.pointee.lpVtbl.pointee.Release(decoder) }
            var frame: UnsafeMutablePointer<IWICBitmapFrameDecode>?
            guard decoder.pointee.lpVtbl.pointee.GetFrame(decoder, 0, &frame) >= 0, let frame else { return nil }
            defer { _ = frame.pointee.lpVtbl.pointee.Release(frame) }
            var width: UINT = 0, height: UINT = 0
            guard frame.pointee.lpVtbl.pointee.GetSize(frame, &width, &height) >= 0, width > 0, height > 0 else { return nil }
            let scale = min(1, 480 / Double(max(width, height)))
            let w = max(1, UINT(Double(width) * scale)), h = max(1, UINT(Double(height) * scale))
            var scaler: UnsafeMutablePointer<IWICBitmapScaler>?
            guard factory.pointee.lpVtbl.pointee.CreateBitmapScaler(factory, &scaler) >= 0, let scaler else { return nil }
            defer { _ = scaler.pointee.lpVtbl.pointee.Release(scaler) }
            let source = UnsafeMutablePointer<IWICBitmapSource>(OpaquePointer(frame))
            var converted: UnsafeMutablePointer<IWICBitmapSource>?
            var format = GUID_WICPixelFormat32bppPBGRA
            guard scaler.pointee.lpVtbl.pointee.Initialize(scaler, source, w, h, WICBitmapInterpolationModeLinear) >= 0,
                  WICConvertBitmapSource(&format, UnsafeMutablePointer<IWICBitmapSource>(OpaquePointer(scaler)), &converted) >= 0,
                  let converted else { return nil }
            defer { _ = converted.pointee.lpVtbl.pointee.Release(converted) }
            let bitmap = WriteableBitmap(Int32(w), Int32(h))
            guard let buffer = bitmap.pixelBuffer, buffer.length >= w * h * 4, let address = try? buffer.buffer,
                  converted.pointee.lpVtbl.pointee.CopyPixels(converted, nil, w * 4, buffer.length, address) >= 0 else { return nil }
            try? bitmap.invalidate()
            let image = WinUI.Image()
            image.stretch = .uniformToFill
            image.source = bitmap
            return image
        }
    }
}

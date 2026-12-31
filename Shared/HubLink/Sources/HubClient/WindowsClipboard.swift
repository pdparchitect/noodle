// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Windows)
import Foundation
import WinSDK
import WinSDK.WIC

public enum WindowsClipboard {
    /// The picture on the clipboard as PNG: as copied, from apps that put a PNG there, or from the bitmap that
    /// screenshots and other apps put there, encoded with Windows Imaging Component.
    public static func picture() -> Data? {
        let pngFormat = "PNG".withCString(encodedAs: UTF16.self) { RegisterClipboardFormatW($0) }
        let hasPNG = pngFormat != 0 && IsClipboardFormatAvailable(pngFormat)
        guard hasPNG || IsClipboardFormatAvailable(UINT(CF_BITMAP)), OpenClipboard(nil) else { return nil }
        defer { CloseClipboard() }
        if hasPNG, let memory = GetClipboardData(pngFormat), let pointer = GlobalLock(memory) {
            defer { GlobalUnlock(memory) }
            return Data(bytes: pointer, count: Int(GlobalSize(memory)))
        }
        guard let bitmap = GetClipboardData(UINT(CF_BITMAP)) else { return nil }
        return png(from: HBITMAP(OpaquePointer(bitmap)))
    }

    /// A bitmap as PNG, through Windows Imaging Component, its alpha ignored, as a screenshot's is often left empty.
    private static func png(from bitmap: HBITMAP) -> Data? {
        var clsid = CLSID_WICImagingFactory, iid = IID_IWICImagingFactory
        var object: UnsafeMutableRawPointer?
        guard CoCreateInstance(&clsid, nil, DWORD(CLSCTX_INPROC_SERVER.rawValue), &iid, &object) >= 0,
              let factory = object?.assumingMemoryBound(to: IWICImagingFactory.self) else { return nil }
        defer { _ = factory.pointee.lpVtbl.pointee.Release(factory) }
        var source: UnsafeMutablePointer<IWICBitmap>?
        guard factory.pointee.lpVtbl.pointee.CreateBitmapFromHBITMAP(factory, bitmap, nil, WICBitmapIgnoreAlpha, &source) >= 0,
              let source else { return nil }
        defer { _ = source.pointee.lpVtbl.pointee.Release(source) }
        var stream: UnsafeMutablePointer<IStream>?
        guard CreateStreamOnHGlobal(nil, true, &stream) >= 0, let stream else { return nil }
        defer { _ = stream.pointee.lpVtbl.pointee.Release(stream) }
        var format = GUID_ContainerFormatPng
        var encoder: UnsafeMutablePointer<IWICBitmapEncoder>?
        guard factory.pointee.lpVtbl.pointee.CreateEncoder(factory, &format, nil, &encoder) >= 0, let encoder else { return nil }
        defer { _ = encoder.pointee.lpVtbl.pointee.Release(encoder) }
        var frame: UnsafeMutablePointer<IWICBitmapFrameEncode>?
        guard encoder.pointee.lpVtbl.pointee.Initialize(encoder, stream, WICBitmapEncoderNoCache) >= 0,
              encoder.pointee.lpVtbl.pointee.CreateNewFrame(encoder, &frame, nil) >= 0, let frame else { return nil }
        defer { _ = frame.pointee.lpVtbl.pointee.Release(frame) }
        let picture = UnsafeMutablePointer<IWICBitmapSource>(OpaquePointer(source))
        guard frame.pointee.lpVtbl.pointee.Initialize(frame, nil) >= 0,
              frame.pointee.lpVtbl.pointee.WriteSource(frame, picture, nil) >= 0,
              frame.pointee.lpVtbl.pointee.Commit(frame) >= 0,
              encoder.pointee.lpVtbl.pointee.Commit(encoder) >= 0 else { return nil }
        // The stream's own length: the memory under it may be larger.
        var length = STATSTG()
        var memory: HGLOBAL?
        guard stream.pointee.lpVtbl.pointee.Stat(stream, &length, DWORD(STATFLAG_NONAME.rawValue)) >= 0,
              GetHGlobalFromStream(stream, &memory) >= 0, let memory, let bytes = GlobalLock(memory) else { return nil }
        defer { GlobalUnlock(memory) }
        return Data(bytes: bytes, count: Int(length.cbSize.QuadPart))
    }
}
#endif

import AppKit
import CryptoKit
import ImageIO
import os
import ReaderCore
import ReaderDesign
import SwiftUI

/// Bounded, content-addressed cover image decode cache that decodes raster image bytes off the
/// main thread via `ImageIO` and caches both decoded `CGImage`s and corrupt-payload failures.
public final class LibraryCoverImageCache: @unchecked Sendable {
    public enum LookupResult: Sendable {
        case hit(CGImage?)
        case miss
    }

    private final class CachedEntry: NSObject {
        let image: CGImage?

        init(image: CGImage?) {
            self.image = image
        }
    }

    private struct LockState {
        var inFlight: [String: Task<CGImage?, Never>] = [:]
        var decodeInvocationCount: Int = 0
        var offMainThreadDecodeCount: Int = 0
    }

    public static let shared = LibraryCoverImageCache()

    private let cache: NSCache<NSString, CachedEntry>
    private let lock = OSAllocatedUnfairLock(initialState: LockState())
    private let maxPixelSize: Int

    public init(
        countLimit: Int = 64,
        totalCostLimit: Int = 32 * 1024 * 1024,
        maxPixelSize: Int = 512
    ) {
        let cache = NSCache<NSString, CachedEntry>()
        cache.countLimit = countLimit
        cache.totalCostLimit = totalCostLimit
        self.cache = cache
        self.maxPixelSize = max(64, maxPixelSize)
    }

    /// Deterministic SHA-256 content key so identical payloads share a cache entry while
    /// same-path cover updates with new bytes automatically miss and decode fresh artwork.
    public static func cacheKey(for data: Data) -> String {
        let digest = SHA256.hash(data: data)
        var hex = String()
        hex.reserveCapacity(64)
        for byte in digest {
            let high = Int(byte >> 4)
            let low = Int(byte & 0x0F)
            hex.append(Self.hexDigits[high])
            hex.append(Self.hexDigits[low])
        }
        return hex
    }

    private static let hexDigits: [Character] = Array("0123456789abcdef")

    public var decodeInvocationCount: Int {
        lock.withLock { $0.decodeInvocationCount }
    }

    public var offMainThreadDecodeCount: Int {
        lock.withLock { $0.offMainThreadDecodeCount }
    }

    public func removeAll() {
        cache.removeAllObjects()
        let tasks = lock.withLock { state -> [Task<CGImage?, Never>] in
            let active = Array(state.inFlight.values)
            state.inFlight.removeAll()
            return active
        }
        for task in tasks {
            task.cancel()
        }
    }

    public func lookup(forKey key: String) -> LookupResult {
        if let entry = cache.object(forKey: key as NSString) {
            return .hit(entry.image)
        }
        return .miss
    }

    /// Decodes `data` off the main thread when not already cached, deduplicating concurrent
    /// decode requests for the same content key.
    public func loadCGImage(for data: Data, key: String? = nil) async -> CGImage? {
        guard !data.isEmpty else {
            return nil
        }
        let resolvedKey = key ?? Self.cacheKey(for: data)
        if case let .hit(cached) = lookup(forKey: resolvedKey) {
            return cached
        }

        let task: Task<CGImage?, Never> = lock.withLock { state in
            if let existing = state.inFlight[resolvedKey] {
                return existing
            }
            let maxPixels = self.maxPixelSize
            let created = Task.detached(priority: .userInitiated) { [weak self] () -> CGImage? in
                self?.decodeAndRecordSynchronously(
                    data: data,
                    key: resolvedKey,
                    maxPixelSize: maxPixels
                )
            }
            state.inFlight[resolvedKey] = created
            return created
        }

        let image = await task.value
        lock.withLock { state in
            if state.inFlight[resolvedKey] == task {
                state.inFlight.removeValue(forKey: resolvedKey)
            }
        }
        return image
    }

    /// Synchronous cached decode used by `LibraryBookCoverView.decodeCoverImage(from:)`.
    func decodeSynchronously(from data: Data) -> CGImage? {
        guard !data.isEmpty else {
            return nil
        }
        let key = Self.cacheKey(for: data)
        if case let .hit(cached) = lookup(forKey: key) {
            return cached
        }
        return decodeAndRecordSynchronously(data: data, key: key, maxPixelSize: maxPixelSize)
    }

    private func decodeAndRecordSynchronously(
        data: Data,
        key: String,
        maxPixelSize: Int
    ) -> CGImage? {
        let decoded = Self.decodeCGImageBytes(from: data, maxPixelSize: maxPixelSize)
        recordDecode(ranOffMainThread: !Thread.isMainThread)
        store(decoded, forKey: key)
        return decoded
    }

    private func recordDecode(ranOffMainThread: Bool) {
        lock.withLock { state in
            state.decodeInvocationCount += 1
            if ranOffMainThread {
                state.offMainThreadDecodeCount += 1
            }
        }
    }

    private func store(_ image: CGImage?, forKey key: String) {
        let cost: Int = if let image {
            max(1, image.bytesPerRow * image.height)
        } else {
            1
        }
        cache.setObject(CachedEntry(image: image), forKey: key as NSString, cost: cost)
    }

    private static func decodeCGImageBytes(from data: Data, maxPixelSize: Int) -> CGImage? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else {
            return nil
        }

        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let pixelWidth = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let pixelHeight = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0

        let cgImage: CGImage?
        if max(pixelWidth, pixelHeight) > maxPixelSize {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        } else {
            let options: [CFString: Any] = [
                kCGImageSourceShouldCacheImmediately: true,
            ]
            cgImage = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
        }

        guard let cgImage, cgImage.width > 0, cgImage.height > 0 else {
            return nil
        }
        return cgImage
    }
}

/// Visual size presets for ``LibraryBookCoverView``.
public enum LibraryBookCoverSize: Hashable, Sendable {
    /// Sidebar row thumbnail (`34 × 46`).
    case compact
    /// Welcome recent-list row thumbnail (`46 × 64`).
    case regular
    /// Featured welcome hero book cover (`96 × 132`).
    case featured

    public var baseDimensions: CGSize {
        switch self {
        case .compact: CGSize(width: 34, height: 46)
        case .regular: CGSize(width: 46, height: 64)
        case .featured: CGSize(width: 96, height: 132)
        }
    }

    public var cornerRadius: CGFloat {
        switch self {
        case .compact: 5
        case .regular: 7
        case .featured: 11
        }
    }

    public var spineWidth: CGFloat {
        switch self {
        case .compact: 3.5
        case .regular: 4.5
        case .featured: 7.5
        }
    }

    public var monogramFontSize: CGFloat {
        switch self {
        case .compact: 12
        case .regular: 16
        case .featured: 30
        }
    }

    public var formatTagFontSize: CGFloat {
        switch self {
        case .compact: 7.5
        case .regular: 8.5
        case .featured: 10.5
        }
    }
}

/// Renders a document's book cover image when supplied, or a deterministic typographic book cover
/// crafted from the entry's metadata and active ``ReaderThemeStyle``.
public struct LibraryBookCoverView: View {
    private let presentation: LibraryEntryPresentation
    private let size: LibraryBookCoverSize
    private let style: ReaderThemeStyle
    private let coverCache: LibraryCoverImageCache

    @State private var loadedKey: String?
    @State private var loadedCGImage: CGImage?

    public init(
        presentation: LibraryEntryPresentation,
        size: LibraryBookCoverSize = .regular,
        style: ReaderThemeStyle
    ) {
        self.init(
            presentation: presentation,
            size: size,
            style: style,
            coverCache: .shared
        )
    }

    init(
        presentation: LibraryEntryPresentation,
        size: LibraryBookCoverSize = .regular,
        style: ReaderThemeStyle,
        coverCache: LibraryCoverImageCache
    ) {
        self.presentation = presentation
        self.size = size
        self.style = style
        self.coverCache = coverCache
    }

    public var body: some View {
        let scale = min(max(style.typography.dynamicTypeScale, 0.9), 1.35)
        let dimensions = CGSize(
            width: (size.baseDimensions.width * scale).rounded(),
            height: (size.baseDimensions.height * scale).rounded()
        )
        let coverData = presentation.coverImageData
        let coverKey = coverData.map(LibraryCoverImageCache.cacheKey(for:))
        let resolvedCGImage: CGImage? = {
            guard let coverKey else { return nil }
            if loadedKey == coverKey {
                return loadedCGImage
            }
            if case let .hit(cachedImage) = coverCache.lookup(forKey: coverKey) {
                return cachedImage
            }
            return nil
        }()
        let radius = size.cornerRadius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        Group {
            if let resolvedCGImage {
                imageCover(image: resolvedCGImage, dimensions: dimensions)
            } else {
                typographicCover(dimensions: dimensions, scale: scale)
            }
        }
        .frame(width: dimensions.width, height: dimensions.height)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                style.palette.border.color,
                lineWidth: style.borderWidth
            )
        )
        .shadow(
            color: Color.black.opacity(style.palette.colorScheme == .dark ? 0.34 : 0.10),
            radius: size == .featured ? 10 : 3,
            x: 0,
            y: size == .featured ? 5 : 1.5
        )
        .task(id: coverKey) {
            guard let coverData, let coverKey else {
                loadedKey = nil
                loadedCGImage = nil
                return
            }
            if case let .hit(cachedImage) = coverCache.lookup(forKey: coverKey) {
                loadedKey = coverKey
                loadedCGImage = cachedImage
                return
            }
            let decoded = await coverCache.loadCGImage(for: coverData, key: coverKey)
            guard !Task.isCancelled else { return }
            loadedKey = coverKey
            loadedCGImage = decoded
        }
        .accessibilityIdentifier(LibraryAccessibilityID.cover(for: presentation.entry.filePath))
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func imageCover(image: CGImage, dimensions: CGSize) -> some View {
        ZStack {
            style.palette.surfaceAlt.color
            Image(decorative: image, scale: 1.0)
                .resizable()
                .scaledToFill()
                .frame(width: dimensions.width, height: dimensions.height)
                .clipped()
        }
    }

    @ViewBuilder
    private func typographicCover(dimensions: CGSize, scale: CGFloat) -> some View {
        let colors = presentation.coverTone.resolvedColors(in: style.palette)
        let spineWidth = size.spineWidth
        let horizontalInset: CGFloat = size == .featured ? 9 : 4
        let verticalInset: CGFloat = size == .featured ? 10 : 4

        ZStack(alignment: .leading) {
            colors.background.color

            // Book spine accent
            Rectangle()
                .fill(colors.spine.color)
                .frame(width: spineWidth)

            // Subtle hairline separating spine from cover face
            Rectangle()
                .fill(colors.border.color.opacity(0.65))
                .frame(width: 0.75)
                .offset(x: spineWidth)

            // Typographic composition on the cover face
            VStack(spacing: size == .featured ? 6 : 2) {
                if size != .compact {
                    Text(presentation.formatDisplayName)
                        .font(.system(size: (size.formatTagFontSize * scale).rounded(), weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(colors.mutedInk.color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Spacer(minLength: 0)

                Text(presentation.monogram)
                    .font(
                        style.typography.readerSwiftUIFont(
                            size: (size.monogramFontSize * scale).rounded(),
                            bold: true
                        )
                    )
                    .foregroundStyle(colors.ink.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .frame(maxWidth: .infinity, alignment: .center)

                Spacer(minLength: 0)

                if size == .featured {
                    Rectangle()
                        .fill(colors.spine.color.opacity(0.55))
                        .frame(height: 1.5)
                        .padding(.horizontal, 8)
                }
            }
            .padding(.leading, spineWidth + horizontalInset)
            .padding(.trailing, horizontalInset)
            .padding(.vertical, verticalInset)
        }
    }

    /// Safely decodes raw image bytes into an `NSImage` only when the payload yields valid non-zero dimensions.
    public static func decodeCoverImage(from data: Data?) -> NSImage? {
        guard let data, !data.isEmpty else {
            return nil
        }
        if let cgImage = LibraryCoverImageCache.shared.decodeSynchronously(from: data) {
            return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        }
        return nil
    }
}

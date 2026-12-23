import Foundation

public enum Category: UInt8, CaseIterable, Sendable {
    case apps, archives, images, audio, video, code, data, documents, other

    public var title: String {
        switch self {
        case .apps: "Apps & binaries"
        case .archives: "Archives & disk images"
        case .images: "Images"
        case .audio: "Audio"
        case .video: "Video"
        case .code: "Code"
        case .data: "Data & databases"
        case .documents: "Documents"
        case .other: "Other"
        }
    }

    private static let extensions: [Category: String] = [
        .apps: "app dylib so o a lib exe dll bundle framework node wasm swiftmodule metallib car nib pyc pyd class rlib rmeta kext appex air ko xpc elf bin hex uf2 tbd dex com",
        .archives: "zip gz tgz bz2 xz 7z rar tar zst lz4 lzma lzfse dmg iso pkg ipa apk jar war deb rpm xip cab img sparseimage sparsebundle qcow2 vmdk vdi vhd vhdx raw aar whl asar utm ipsw crx xpi msi cpio br aea",
        .images: "jpg jpeg png gif heic heif webp tif tiff bmp svg ico icns psd psb ai eps raf cr2 cr3 nef arw dng orf rw2 exr hdr avif jxl xcf tga ktx dds icon procreate afphoto afdesign",
        .audio: "mp3 wav aif aiff flac m4a aac ogg opus wma caf mid midi alac m4b m4p sf2 sfz nki ncw rex als band logicx amr",
        .video: "mp4 mov mkv avi m4v webm mpg mpeg wmv flv 3gp mts m2ts vob mxf braw r3d prproj ogv",
        .code: "swift c h cpp cc cxx hpp hh m mm rs go py ipynb js mjs cjs jsx tsx java kt scala rb php pl sh zsh bash lua r jl cs fs dart vue svelte css scss sass less html htm xhtml sql asm s ino cmake gradle map patch diff pyi strings swiftinterface tcl vim el clj ex exs erl hs ml d proto graphql glsl metal hlsl",
        .data: "json xml yaml yml toml plist db sqlite sqlite3 db3 sqlitedb wal csv tsv parquet arrow npy npz h5 hdf5 pkl pickle safetensors gguf ggml onnx pt pth ckpt mlmodel mlpackage mlmodelc espresso dat log idx index pack ldb sst mdb realm store tflite pb bson ndjson jsonl cache lock tmp bak blob ibd frm wt tracev3 dsc bom shm",
        .documents: "pdf doc docx xls xlsx ppt pptx odt ods odp rtf rtfd txt md markdown pages numbers key epub mobi azw3 tex bib chm djvu ttf otf ttc woff woff2 eml emlx msg pst ics vcf step stp stl 3mf obj blend dwg dxf f3d fcstd scad kicad_pcb kicad_sch",
    ]

    static let byExtension: [String: Category] = {
        var out: [String: Category] = [:]
        for (category, list) in extensions {
            for ext in list.split(separator: " ") { out[String(ext)] = category }
        }
        return out
    }()
}

/// One distinct file extension, with totals over the whole scan.
public struct FileKind: Sendable {
    public let ext: String
    public let category: Category
    public internal(set) var bytes: Int64 = 0
    public internal(set) var count: Int = 0
}

/// Lower-cased ASCII extension packed into 16 bytes, so lookups never allocate.
struct ExtensionKey: Hashable {
    var lo: UInt64 = 0
    var hi: UInt64 = 0

    /// Nil when the name has no plausible extension (none, too long, purely numeric).
    init?(name: UnsafeBufferPointer<UInt8>) {
        let n = name.count
        var i = n - 1
        let limit = max(1, n - 17)
        while i >= limit, name[i] != UInt8(ascii: ".") { i -= 1 }
        guard i >= limit, i < n - 1 else { return nil }
        var letters = false
        var shift: UInt64 = 0
        for j in (i + 1)..<n {
            var c = name[j]
            switch c {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"): c |= 0x20; letters = true
            case UInt8(ascii: "a")...UInt8(ascii: "z"): letters = true
            case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "_"), UInt8(ascii: "-"), UInt8(ascii: "+"): break
            default: return nil
            }
            if shift < 64 { lo |= UInt64(c) << shift } else { hi |= UInt64(c) << (shift - 64) }
            shift += 8
        }
        guard letters else { return nil }
    }

    var string: String {
        var bytes: [UInt8] = []
        for word in [lo, hi] {
            for s in stride(from: UInt64(0), to: 64, by: 8) {
                let b = UInt8(truncatingIfNeeded: word >> s)
                if b != 0 { bytes.append(b) }
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

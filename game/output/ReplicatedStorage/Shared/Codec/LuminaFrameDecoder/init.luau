-- Compiled from Luau: ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/init.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
-- LuminaFrameDecoder — Main's decoder for the Lumina Frame Codec (LFC1).
--
-- Lumina owns rendering and every encoder (siper-studios-lumina-engine
-- WebAssembly/Rust/src/codec). Main only decodes: container -> stages (LZ4, rANS,
-- PackBits) -> image profile (raw, QOI, PNG-filter, palette, Quantum Alpha, DCT,
-- WebP lossless) -> RGBA8 for EditableImage:WritePixelsBuffer. Delta frames patch dirty
-- tiles onto the previous frame; replay frames reuse it.
--
--   local Lfc = require(ReplicatedStorage.Shared.Codec.LuminaFrameDecoder)
--   local decoder = Lfc.newDecoder()
--   local pixels, info = decoder:decode(containerBuffer)

local Api = require(script.Api)

return Api.build({
    Crc32 = require(script.Crc32),
    Rans = require(script.Rans),
    Lz4 = require(script.Lz4),
    PackBits = require(script.PackBits),
    Qoi = require(script.Qoi),
    PngFilter = require(script.PngFilter),
    Palette = require(script.Palette),
    QuantumAlpha = require(script.QuantumAlpha),
    Dct = require(script.Dct),
    Vp8l = require(script.Vp8l),
    Base90 = require(script.Base90),
    Packet = require(script.Packet),
})

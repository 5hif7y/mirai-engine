[[vk::binding(VIS_BIN_SLOT, 0)]] StructuredBuffer<uint> bins : register(MIRAI_REGISTER(t, VIS_BIN_SLOT), space0);
bool visibility_pixel(uint3 group, uint lane, out uint2 pixel) {
    pixel = 0u;
#if defined(MIRAI_IMPORT) || !defined(MIRAI_HAS_SURFACE_PROGRAM)
    // With rows alone the ordinary 8x8 screen grid is already one bin.
    if (params.programs == 0u) {
        pixel = group.xy * 8u + uint2(lane & 7u, lane >> 3u);
        if (any(pixel >= uint2(frame.resolution))) return false;
    } else
#endif
    {
        uint block = group.x + group.y * 65535u;
        uint tiles = bins[params.program];
        uint base = bins[4u * params.programs + params.program];
        uint offset = block;
        if (block >= tiles) {
            uint index = (block - tiles) * 64u + lane;
            if (index >= bins[params.programs + params.program]) return false;
            offset = tiles + index;
        }
        uint entry = bins[base + offset];
        pixel = uint2(entry & 0x3fffu, entry >> 14u);
        if (block < tiles) pixel += uint2(lane & 7u, lane >> 3u);
    }
    return true;
}

package upgrade

import "base:intrinsics"
import "core:mem"
import vmem "core:mem/virtual"
import "mirai:asset"
import "mirai:std/compressor/data"
import "mirai:std/serial"

// Streams 0 to 1: a stream held pieces of 4 MiB of raw bytes and a table of
// the stored size of each. It holds pieces of 64 KiB now, and where each
// ends.
//
//   u8 0
//   u32 the format of its pieces (asset.STORED: the bytes as they are)
//   u32 count of pieces, u32 stored size of each
//   the pieces
//
// Whatever its kind, a file whose chunks are such streams is read here, with
// the decoder of that version, before any step of its kind: its chunks
// decoded, as a file that stores them as they are, which the build reads
// and writes again with the streams it writes. A mesh of version 14 holds a
// stream for the block of each of its pages too, inside its page_data.

// The STREAM_VERSION this step leaves: the one the build reads.
STREAMS_LAST :: 1

@(private="file") STREAM_0_HEAD :: 9
@(private="file") STREAM_0_PIECE :: 4<<20
@(private="file") STREAM_0_MAX :: 1<<30
// More than the block of a page of a mesh of version 14 decodes to.
@(private="file") PAGE_14_BYTES :: 1<<20

@(private="file")
u32_at :: #force_inline proc "contextless" (bytes:[]u8,at:int) -> u32 {
    return u32(intrinsics.unaligned_load((^u32le)(raw_data(bytes[at:at+4]))))
}

// A stream of version 0 into all of dst, which is its decoded size.
@(private)
stream_0_unpack :: proc(d:^asset.Stream_Decoder,src,dst:[]u8) -> asset.Error {
    if len(src)<STREAM_0_HEAD || src[0]!=0 || len(dst)>=STREAM_0_MAX {return .Corrupt}
    format:=data.Format(u32_at(src,1))
    pieces:=1 if format==asset.STORED else max((len(dst)+STREAM_0_PIECE-1)/STREAM_0_PIECE,1)
    if u32_at(src,5)!=u32(pieces) {return .Corrupt}
    first:=STREAM_0_HEAD+pieces*4
    if first>len(src) {return .Corrupt}
    stored:=u64(first)
    for piece in 0..<pieces {stored+=u64(u32_at(src,STREAM_0_HEAD+piece*4))}
    if stored!=u64(len(src)) {return .Corrupt}
    if format==asset.STORED {
        if len(src)-first!=len(dst) {return .Corrupt}
        copy(dst,src[first:])
        return .None
    }
    at:=first
    for piece in 0..<pieces {
        size:=int(u32_at(src,STREAM_0_HEAD+piece*4))
        raw:=dst[piece*STREAM_0_PIECE:min(len(dst),(piece+1)*STREAM_0_PIECE)]
        if len(raw)>0 {
            #partial switch data.decode(d,format,src[at:][:size],raw) {
            case .None:
            case .Unknown_Format: return .Codec_Missing
            case .Out_Of_Memory: return .Out_Of_Memory
            case: return .Corrupt
            }
        }
        at+=size
    }
    return .None
}

// The version of the streams of a file, from data, its first bytes or all of
// it: that of the first chunk its directory says is one, read from the file
// at path when data does not reach it. False for what is no asset, has no
// stream or does not say.
@(private)
streams_version :: proc(data:[]u8,path:="") -> (version:u8,found:bool) {
    header,error:=asset.header_read(data)
    if error!=.None {return}
    size:=int(header.chunk_count)*asset.CHUNK_ENTRY_SIZE
    read,directory:[]u8
    defer delete(read)
    if asset.HEADER_SIZE+size<=len(data) {
        directory=data[asset.HEADER_SIZE:][:size]
    } else if path!="" {
        no_room:mem.Allocator_Error
        if read,no_room=make([]u8,size);no_room!=nil || serial.file_read_range(path,asset.HEADER_SIZE,read)!=.None {return}
        directory=read
    }
    for at:=0;at<len(directory);at+=asset.CHUNK_ENTRY_SIZE {
        entry:=intrinsics.unaligned_load((^asset.Chunk_Entry)(raw_data(directory[at:])))
        if entry.compression!=.Stream || entry.size==0 {continue}
        if entry.offset<u64(len(data)) {return data[entry.offset],true}
        first:[1]u8
        if path=="" || entry.offset>u64(max(i64)) || serial.file_read_range(path,i64(entry.offset),first[:])!=.None {return}
        return first[0],true
    }
    return
}

// Whether the file at path holds streams of version 0.
@(private)
file_streams_0 :: proc(path:string) -> bool {
    head:[asset.REGISTRY_HEAD]u8
    bytes,_,error:=serial.file_read_head(path,head[:])
    if error!=.None {return false}
    version,found:=streams_version(bytes,path)
    return found && version==0
}

// What an import recorded of a file it wrote (asset.written_hash), also of
// one with streams of version 0: its chunks stored as they are hash the same.
@(private)
written_hash :: proc(file:[]u8) -> u64 {
    if hash:=asset.written_hash(file);hash!=0 {return hash}
    if version,found:=streams_version(file);!found || version!=0 {return 0}
    opened,error:=streams_0(file)
    defer mem.free_bytes(opened)
    return asset.written_hash(opened) if error==.None else 0
}

// The file data is, whose chunks are streams of version 0, with every chunk
// stored as it is: what the build opens. A file that is not what was written
// is Corrupt, as one whose directory or streams contradict themselves.
@(private)
streams_0 :: proc(file:[]u8,allocator:=context.allocator) -> (out:[]u8,error:asset.Error) {
    header:=asset.header_read(file) or_return
    if header.total_size>u64(len(file)) {return nil,.Truncated}
    if header.total_size<u64(len(file)) || asset.blob_hash(file)!=header.content_hash {return nil,.Corrupt}
    count:=int(header.chunk_count)
    directory_end:=u64(asset.HEADER_SIZE)+u64(count)*asset.CHUNK_ENTRY_SIZE

    arena:vmem.Arena
    defer vmem.arena_destroy(&arena)
    scratch:=vmem.arena_allocator(&arena)
    decoder:asset.Stream_Decoder
    asset.stream_decoder_init(&decoder,scratch) or_return
    defer asset.stream_decoder_destroy(&decoder)
    chunks,no_chunks:=make([]asset.Build_Chunk,count,scratch)
    if no_chunks!=nil {return nil,.Out_Of_Memory}
    total:=u64(0)
    for &chunk,i in chunks {
        entry:=intrinsics.unaligned_load((^asset.Chunk_Entry)(raw_data(file[asset.HEADER_SIZE+i*asset.CHUNK_ENTRY_SIZE:])))
        alignment:=u64(1)<<min(entry.alignment_log2,63)
        if entry.alignment_log2>asset.MAX_ALIGNMENT_LOG2 || alignment>u64(header.alignment) || entry.offset&(alignment-1)!=0 {return nil,.Corrupt}
        if entry.offset<directory_end || entry.offset>header.total_size || entry.size>header.total_size-entry.offset {return nil,.Corrupt}
        if entry.uncompressed_size>asset.DEFAULT_MEMORY_LIMIT-total {return nil,.Too_Large}
        total+=entry.uncompressed_size
        stored:=file[entry.offset:][:entry.size]
        chunk={tag=entry.tag,index=entry.index,alignment=int(alignment),data=stored}
        switch entry.compression {
        case .None:
            if entry.uncompressed_size!=entry.size {return nil,.Corrupt}
        case .Stream:
            if entry.uncompressed_size>=STREAM_0_MAX {return nil,.Corrupt}
            raw,no_raw:=make([]u8,int(entry.uncompressed_size),scratch)
            if no_raw!=nil {return nil,.Out_Of_Memory}
            // A chunk of the version the build reads is read as the build reads it.
            if len(stored)>0 && stored[0]==0 {stream_0_unpack(&decoder,stored,raw) or_return}
            else {asset.unpack(&decoder,stored,raw) or_return}
            chunk.data=raw
        case:
            return nil,.Corrupt
        }
    }
    w:serial.Writer
    serial.writer_init(&w,allocator=allocator)
    held:=make([dynamic]u8,scratch)
    if error=asset.blob_build(&w,header.kind,header.kind_version,header.id,header.owner,header.flags,chunks,&held);error!=.None {
        serial.writer_destroy(&w)
        return nil,error
    }
    return serial.writer_take(&w),.None
}

// The blocks of the pages of a mesh of version 14, each a stream of version
// 0 in its page_data, as streams the build reads: of the same bytes, whether
// its words or their coding, and its pages pointing at them.
@(private)
mesh_14_blocks :: proc(doc:^asset.Document) -> asset.Error {
    Page_14 :: struct {
        first_cluster,cluster_count:u32,
        first_vertex,vertex_count:u32,
        first_triangle,triangle_words:u32,
        level:u32,
        words:u32,
        data_offset:u32,
        data_bytes:u32,
        coded_bytes:u32,
    }
    if doc.kind!=asset.KIND_MESH || doc.kind_version!=14 {return .None}
    pages_table,has_pages:=asset.document_table(doc,"pages")
    data_table,has_data:=asset.document_table(doc,"page_data")
    if !has_pages || !has_data {return .None}
    if len(doc.tables[pages_table].columns)!=1 || len(doc.tables[data_table].columns)!=1 {return .Corrupt}
    pages_column,data_column:=&doc.tables[pages_table].columns[0],&doc.tables[data_table].columns[0]
    if pages_column.size!=size_of(Page_14) || data_column.size!=1 {return .Corrupt}
    pages:=mem.slice_data_cast([]Page_14,pages_column.data)
    old:=data_column.data

    arena:vmem.Arena
    defer vmem.arena_destroy(&arena)
    scratch:=vmem.arena_allocator(&arena)
    decoder:asset.Stream_Decoder
    asset.stream_decoder_init(&decoder,scratch) or_return
    defer asset.stream_decoder_destroy(&decoder)
    encoder:asset.Stream_Encoder
    asset.stream_encoder_init(&encoder,scratch) or_return
    defer asset.stream_encoder_destroy(&encoder)
    raw,no_raw:=make([]u8,PAGE_14_BYTES,scratch)
    packed,no_packed:=make([]u8,asset.pack_bound(PAGE_14_BYTES),scratch)
    blocks,no_blocks:=make([dynamic]u8,0,len(old),scratch)
    if no_raw!=nil || no_packed!=nil || no_blocks!=nil {return .Out_Of_Memory}
    for &page in pages {
        if page.data_bytes==0 {continue}
        if u64(page.data_offset)+u64(page.data_bytes)>u64(len(old)) {return .Corrupt}
        block:=old[page.data_offset:][:page.data_bytes]
        switch block[0] {
        case 0:
            size:=u64(page.coded_bytes) if page.coded_bytes>0 else u64(page.words)*4
            if size>PAGE_14_BYTES || len(block)<STREAM_0_HEAD {return .Corrupt}
            stream_0_unpack(&decoder,block,raw[:size]) or_return
            codecs:=asset.Codecs.None if data.Format(u32_at(block,1))==asset.STORED else asset.Codecs.Compressed
            written:=asset.pack(&encoder,.Fast,codecs,raw[:size],packed) or_return
            block=packed[:written]
        case STREAMS_LAST:
        case:
            return .Corrupt
        }
        if len(blocks)+len(block)>int(max(u32)) {return .Too_Large}
        page.data_offset,page.data_bytes=u32(len(blocks)),u32(len(block))
        if _,no_room:=append(&blocks,..block);no_room!=nil {return .Out_Of_Memory}
    }
    asset.document_resize(doc,data_table,len(blocks)) or_return
    copy(doc.tables[data_table].columns[0].data,blocks[:])
    return .None
}

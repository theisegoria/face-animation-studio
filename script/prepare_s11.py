#!/usr/bin/env python3
"""Repack FaceNinja S-11 from the pinned CC BY 4.0 release. Python 3.10+, standard library."""
import argparse, copy, hashlib, json, math, struct, zlib
from pathlib import Path

SHA = 'a58438cfd40ebba5c0900f27a08ba071811086d66947a6d076833035180faf0f'
SOURCE = ('https://huggingface.co/datasets/faceninjahq/sample-heads/blob/'
          '4b3804cf57f69fdeacd3a73899f26d7bddda4155/heads/S-11/downloads/FaceNinja-sample-S-11-glb-arkit.glb')
CREDIT = 'Sample head S-11 by FaceNinja (https://faceninja.net/), CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/).'
CHANGES = ('Repacked morph positions without quantisation. Omitted morph normals. '
           'Filtered the skin normal map to 2048 x 2048 and renormalised vectors. '
           'Added a grayscale vertex tint for occlusion inside the mouth. '
           'Bound the bust to shoulder and head joints with a weighted neck.')

def digest(data):
    return hashlib.sha256(data).hexdigest()

def unpack(data):
    magic, version, length, size, kind = struct.unpack_from('<4sIII4s', data)
    if (magic, version, length, kind) != (b'glTF', 2, len(data), b'JSON'):
        raise ValueError('Unexpected glTF header')
    chunk, name = struct.unpack_from('<I4s', data, 20 + size)
    if name != b'BIN\0' or chunk + 28 + size != len(data):
        raise ValueError('Expected a single embedded GLB binary chunk')
    return json.loads(data[20:20+size]), memoryview(data)[28+size:]

def view(doc, data, index):
    item = doc['bufferViews'][index]
    start = item.get('byteOffset', 0)
    return data[start:start + item['byteLength']]

def unfilter(image, channels):
    """The pinned input uses 8-bit RGB/RGBA, no interlacing, and Sub, Average or Paeth."""
    offset = 8
    compressed = bytearray()
    while offset < len(image):
        size, kind = struct.unpack_from('>I4s', image, offset)
        payload = image[offset+8:offset+8+size]
        if kind == b'IHDR' and struct.unpack('>IIBBBBB', payload) != (4096,4096,8,2 if channels == 3 else 6,0,0,0):
            raise ValueError('Unexpected texture encoding')
        if kind == b'IDAT':
            compressed.extend(payload)
        offset += 12+size
    raw = zlib.decompress(compressed)
    stride = 4096*channels
    prev = bytearray(channels+stride)
    for y in range(4096):
        start = (stride+1)*y
        row = bytearray(channels) + raw[start+1:start+1+stride]
        mode = raw[start]
        if mode == 3:
            for i in range(channels, len(row)):
                row[i] = (row[i] + ((row[i-channels]+prev[i]) >> 1)) & 255
        elif mode == 4:
            for i in range(channels, len(row)):
                a,b,c = row[i-channels],prev[i],prev[i-channels]
                pa,pb,pc = abs(b-c),abs(a-c),abs(a+b-2*c)
                value = a if pa <= pb and pa <= pc else b if pb <= pc else c
                row[i] = (row[i]+value) & 255
        elif mode == 1:
            for i in range(channels, len(row)):
                row[i] = (row[i]+row[i-channels]) & 255
        else:
            raise ValueError('Unexpected filter')
        yield row[channels:]
        prev = row

def png_chunk(tag, data):
    return struct.pack('>I',len(data)) + tag + data + struct.pack('>I',zlib.crc32(tag+data))

def half_normals(image):
    """Area average signed tangent vectors, then renormalise and round once to RGB8."""
    rows = unfilter(image,3)
    encoded = bytearray()
    previous = bytearray(2048*3)
    for a,b in zip(rows,rows):
        row = bytearray(2048*3)
        for j in range(0,len(row),3):
            i = j*2
            x = a[i]+a[i+3]+b[i]+b[i+3]-510
            y = a[i+1]+a[i+4]+b[i+1]+b[i+4]-510
            z = a[i+2]+a[i+5]+b[i+2]+b[i+5]-510
            scale = 127.5 / math.sqrt(x*x+y*y+z*z)
            row[j] = min(255, int(128+x*scale))
            row[j+1] = min(255, int(128+y*scale))
            row[j+2] = min(255, int(128+z*scale))
        encoded.append(3)
        for j,value in enumerate(row):
            left = row[j-3] if j >= 3 else 0
            encoded.append((value-((left+previous[j]) >> 1)) & 255)
        previous = row
    compressor = zlib.compressobj(9, zlib.DEFLATED, 15, 9, zlib.Z_HUFFMAN_ONLY)
    packed = compressor.compress(encoded) + compressor.flush()
    return (b'\x89PNG\r\n\x1a\n' + png_chunk(b'IHDR',struct.pack('>IIBBBBB',2048,2048,8,2,0,0,0))
            + png_chunk(b'IDAT',packed) + png_chunk(b'IEND',b''))

def pack(source):
    if digest(source) != SHA:
        raise ValueError('Expected the exact FaceNinja CC BY 4.0 S-11 GLB at '+SOURCE)
    doc, raw = unpack(source)
    out = copy.deepcopy(doc)
    out['asset']['copyright'] = CREDIT
    out['asset']['extras'].update({'source': SOURCE, 'sourceSHA256': SHA,
                                    'credit': CREDIT, 'license': 'https://creativecommons.org/licenses/by/4.0/',
                                    'changes': CHANGES})
    out['accessors'], out['bufferViews'] = [], []
    binary = bytearray()
    shared = {}

    def add_block(block, target=None):
        key = (target, digest(block))
        # Shared dense vertex views require explicit strides. Share only sparse streams.
        if target is None and key in shared:
            return shared[key]
        index = len(out['bufferViews'])
        shared[key] = index
        binary.extend(b'\0' * (-len(binary) % 4))
        item = {'buffer': 0, 'byteOffset': len(binary), 'byteLength': len(block)}
        if target:
            item['target'] = target
        out['bufferViews'].append(item)
        binary.extend(block)
        return index

    for i, image in enumerate(out['images']):
        data = view(doc, raw, image['bufferView'])
        if i == 2:
            data = half_normals(data)
        image['bufferView'] = add_block(data)

    def add_accessor(index, delta=False):
        acc = doc['accessors'][index].copy()
        block = doc['bufferViews'][acc['bufferView']]
        data = view(doc, raw, acc.pop('bufferView'))
        acc.pop('byteOffset', None)
        if delta:
            # Test all 96 bits, retaining negative zero or tiny displacements.
            occupied = [k for k, xyz in enumerate(struct.iter_unpack('<III', data)) if xyz != (0,0,0)]
            # An explicit zero patch keeps otherwise empty targets visible to loaders
            # that skip accessors without either a buffer view or a sparse member.
            if not occupied:
                occupied = [0]
            if len(occupied)*14 < len(data):
                ids = struct.pack('<%dH' % len(occupied), *occupied)
                values = b''.join(data[k*12:k*12+12] for k in occupied)
                acc['sparse'] = {'count': len(occupied),
                                 'indices': {'bufferView':add_block(ids), 'componentType':5123},
                                 'values': {'bufferView':add_block(values)}}
        if 'sparse' not in acc:
            acc['bufferView'] = add_block(data, block.get('target'))
        out['accessors'].append(acc)
        return len(out['accessors'])-1

    for p in out['meshes'][0]['primitives']:
        p['attributes'] = {k: add_accessor(v) for k,v in p['attributes'].items()}
        p['indices'] = add_accessor(p['indices'])
        p['targets'] = [{'POSITION':add_accessor(t['POSITION'],True)} for t in p['targets']]

    # The source combines the tongue, gums and teeth in one primitive.
    # Estimate cavity shading in the original rest pose, in metres, so it
    # follows the geometry in the app and in other glTF viewers. Never change
    # the actual tongue or jaw displacement to fix a lighting problem.
    model = doc['meshes'][0]
    mouth_id = next(i for i,p in enumerate(model['primitives'])
                    if doc['materials'][p['material']]['name'] == 'Teeth')
    mouth = model['primitives'][mouth_id]
    tongue_slot = model['extras']['targetNames'].index('tongueOut')

    def vectors(accessor):
        data = view(doc, raw, doc['accessors'][accessor]['bufferView'])
        return struct.iter_unpack('<fff', data)

    pigment = bytearray()
    for xyz, delta in zip(vectors(mouth['attributes']['POSITION']),
                          vectors(mouth['targets'][tongue_slot]['POSITION']), strict=True):
        # Near the incisors, the visible tooth enamel receives more light
        # than the tongue behind it. Fade both toward the rear of the mouth.
        t = min(1.0, max(0.0, (xyz[2] - 0.088) / 0.027))
        direct = t*t*(3.0 - 2.0*t)
        shade = 0.025 + (0.17 if any(delta) else 0.62) * direct
        level = round(255 * shade)
        pigment.extend((level, level, level, 255))
    material_id = len(out['accessors'])
    out['accessors'].append(dict(bufferView=add_block(pigment,34962), componentType=5121,
                                 type='VEC4', count=len(pigment)//4, normalized=True))
    out['meshes'][0]['primitives'][mouth_id]['attributes']['COLOR_0'] = material_id

    # A two-joint linear blend skin in the source's metre coordinates.
    # The upper cervical pivot sits below the ear line. Keep the oral cavity,
    # eyeballs and corneas rigidly on the head. The front of the jaw projects
    # over the neck, so a horizontal cutoff alone would stretch the chin.
    def head_weight(x, y, z):
        def smooth(unit):
            t = min(1.0, max(0.0, unit))
            return t*t*(3.0 - 2.0*t)
        throat = smooth((y + 0.139) / 0.094)
        chin = smooth((z - 0.039) / 0.046) * smooth((y + 0.125) / 0.040)
        return round(255 * (throat + (1 - throat) * chin))

    assert doc['nodes'] == [{'mesh': 0, 'name': 'Head'}] and doc['scenes'][0]['nodes'] == [0]
    pivot = (0.0, -0.026, -0.006)
    out['nodes'] = [{'name': 'S-11', 'mesh': 0, 'skin': 0},
                    {'name': 'Shoulders', 'children': [2]},
                    {'name': 'Head', 'translation': list(pivot)}]
    out['scenes'][0]['nodes'] = [0, 1]
    matrices = b''.join(struct.pack('<16f', 1,0,0,0, 0,1,0,0, 0,0,1,0, -x,-y,-z,1)
                        for x,y,z in [(0,0,0), pivot])
    out['skins'] = [{'joints': [1, 2], 'skeleton': 1, 'inverseBindMatrices': len(out['accessors'])}]
    out['accessors'].append(dict(bufferView=add_block(matrices), componentType=5126, type='MAT4', count=2))
    for p, original in zip(out['meshes'][0]['primitives'], model['primitives'], strict=True):
        skin = doc['materials'][p['material']]['name'] == 'Head_Skin'
        joints, weights = bytearray(), bytearray()
        for xyz in vectors(original['attributes']['POSITION']):
            value = head_weight(*xyz) if skin else 255
            if value == 255:
                joints.extend((1, 0, 0, 0))
                weights.extend((255, 0, 0, 0))
            else:
                joints.extend((0, int(value > 0), 0, 0))
                weights.extend((255-value, value, 0, 0))
        for key, block in [('JOINTS_0', joints), ('WEIGHTS_0', weights)]:
            p['attributes'][key] = len(out['accessors'])
            item = dict(bufferView=add_block(block,34962), componentType=5121,
                        type='VEC4', count=len(block)//4)
            if key == 'WEIGHTS_0':
                item['normalized'] = True
            out['accessors'].append(item)

    out['buffers'] = [{'byteLength': len(binary)}]
    binary.extend(b'\0' * (-len(binary)%4))
    meta = json.dumps(out,sort_keys=True,separators=(',',':'),allow_nan=False).encode('utf-8')
    meta += b' ' * (-len(meta)%4)
    return (struct.pack('<4sIII4s', b'glTF', 2, 28+len(meta)+len(binary), len(meta), b'JSON') + meta
            + struct.pack('<I4s',len(binary),b'BIN\0') + binary)

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    result = pack(args.source.read_bytes())
    print(f'{len(result)} bytes, {digest(result)}')
    if len(result) >= 42*1024*1024:
        raise ValueError('Result exceeds the size budget')
    with args.output.open('xb') as f:
        f.write(result)

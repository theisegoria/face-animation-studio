"""Verify exact S-11 geometry, dynamic channels and texture provenance."""
from pathlib import Path
from hashlib import sha256
from base64 import b64decode
import struct, json, collections, sys, zlib

def digest(data):
    return sha256(data).hexdigest()

class Model:
    def __init__(self,path):
        raw = path.read_bytes()
        self.size, self.hash = len(raw), digest(raw)
        if path.suffix == '.glb':
            size, = struct.unpack_from('<I',raw,12)
            self.data = json.loads(raw[20:20+size])
            self.bin = [memoryview(raw)[28+size:]]
        else:
            self.data = json.loads(raw)
            self.bin = [memoryview(b64decode(s['uri'].split(',')[1],validate=True)) for s in self.data['buffers']]
        for b,v in zip(self.bin,self.data['buffers'],strict=True):
            assert len(b) >= v['byteLength']
        assert len(self.data['meshes']) == 1
        self.mesh = self.data['meshes'][0]
        self.names = self.mesh['extras']['targetNames']
        self.primitives = self.mesh['primitives']
        assert len(self.names)==len(set(self.names))==52 and len(self.primitives)==6
    def block(self,n):
        v = self.data['bufferViews'][n]
        start = v.get('byteOffset',0)
        assert start % 4 == 0 and 'byteStride' not in v
        return self.bin[v['buffer']][start:start+v['byteLength']]
    def read(self,n):
        item = self.data['accessors'][n]
        assert item.get('byteOffset',0)==0 and item['componentType'] in (5125,5126)
        stride = {'SCALAR':4,'VEC2':8,'VEC3':12,'VEC4':16}[item['type']]
        count = item['count']
        result = bytearray(count*stride)
        if 'bufferView' in item:
            result[:] = self.block(item['bufferView'])
        if 'sparse' in item:
            s = item['sparse']
            assert s['indices']['componentType']==5123 and 0<s['count']<=count
            index = struct.unpack('<%dH'%s['count'],self.block(s['indices']['bufferView']))
            assert sorted(set(index)) == list(index) and index[-1]<count
            val = self.block(s['values']['bufferView'])
            assert len(val)==stride*s['count']
            for k,j in enumerate(index):
                result[j*stride:(j+1)*stride]=val[k*stride:(k+1)*stride]
        assert len(result)==count*stride
        return bytes(result)

def dims(buf):
    if buf[:8]==b'\x89PNG\r\n\x1a\n':
        return list(struct.unpack_from('>II',buf,16))
    assert buf[:2]==b'\xff\xd8'
    i=2
    while buf[i+1] not in (0xc0,0xc1,0xc2):
        i+=2+struct.unpack_from('>H',buf,i+2)[0]
    return list(reversed(struct.unpack_from('>HH',buf,i+5)))

def main():
    src,packed,exported = [Model(Path(p)) for p in sys.argv[1:]]
    assert src.hash == 'a58438cfd40ebba5c0900f27a08ba071811086d66947a6d076833035180faf0f'
    assert packed.size<42*1024*1024 and exported.size < 64*1024*1024
    assert packed.bin[0]==exported.bin[0]
    assert src.names == packed.names == exported.names
    assert src.data['materials']==packed.data['materials']==exported.data['materials']
    assert src.data['textures']==packed.data['textures']==exported.data['textures']
    assert src.data['nodes']==[{'name':'Head','mesh':0}]
    assert packed.data['nodes']==exported.data['nodes']
    assert packed.data['skins']==exported.data['skins']
    assert packed.data['scenes']==exported.data['scenes']
    assert packed.data['scenes'][0]['nodes']==[0,1]
    nodes=packed.data['nodes']
    assert nodes[0]['mesh']==0 and nodes[0]['skin']==0
    assert nodes[1]=={'name':'Shoulders','children':[2]}
    assert nodes[2]['name']=='Head'
    skin=packed.data['skins'][0]
    assert skin['joints']==[1,2] and skin['skeleton']==1
    ib=packed.data['accessors'][skin['inverseBindMatrices']]
    assert (ib['type'], ib['componentType'], ib['count'])==('MAT4',5126,2)
    x,y,z=nodes[2]['translation']
    expected_bind=struct.pack('<16f',1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1)
    actual_bind=bytes(packed.block(ib['bufferView']))
    assert struct.unpack('<32f',actual_bind)==struct.unpack('<32f',expected_bind+struct.pack('<16f',1,0,0,0,0,1,0,0,0,0,1,0,-x,-y,-z,1))
    assert packed.data['asset']==exported.data['asset']
    assert packed.data['asset']['extras']['sourceSHA256']==src.hash
    assert packed.data['asset']['copyright'].find('CC BY 4.0')>=0
    channels=exported.data['animations'][0]['channels']
    assert len(channels)==2 and {c['target']['path']:c['target']['node'] for c in channels}=={'weights':0,'rotation':2}
    anim=exported.data['animations'][0]
    s=anim['samplers'][next(c['sampler'] for c in channels if c['target']['path']=='weights')]
    frames=len(exported.read(s['input']))//4
    weights=struct.unpack('<%df'%(frames*52),exported.read(s['output']))
    assert frames==96 and len(set(weights))>10
    dense = [a['bufferView'] for a in packed.data['accessors'] if 'bufferView' in a]
    assert len(dense)==len(set(dense))
    report={'source_sha256':src.hash,'compact_sha256':packed.hash,'export_sha256':exported.hash,
            'source_bytes':src.size,'compact_bytes':packed.size,'export_bytes':exported.size,
            'morphs':src.names,'animation_frames':frames,'materials':[],'textures':[]}
    active=[0]*52
    for a,b,c in zip(src.primitives,packed.primitives,exported.primitives,strict=True):
        assert a['material']==b['material']==c['material']
        name=src.data['materials'][a['material']]['name']
        expected = set(a['attributes']) | {'JOINTS_0','WEIGHTS_0'} | ({'COLOR_0'} if name == 'Teeth' else set())
        assert expected==b['attributes'].keys()==c['attributes'].keys()
        if name == 'Teeth':
            attr=packed.data['accessors'][b['attributes']['COLOR_0']]
            assert attr['normalized'] and attr['componentType']==5121 and attr['count']==4595
        item={'name':name, 'sha256':{},'displaced':{}}
        assert b['attributes']==c['attributes']
        count=src.data['accessors'][a['attributes']['POSITION']]['count']
        def skin_data(key):
            attr=packed.data['accessors'][b['attributes'][key]]
            assert (attr['type'],attr['componentType'],attr['count'])==('VEC4',5121,count)
            assert attr.get('normalized',False)==(key=='WEIGHTS_0')
            return struct.iter_unpack('<4B',packed.block(attr['bufferView']))
        counts=collections.Counter()
        for xyz,joint,value in zip(struct.iter_unpack('<fff',src.read(a['attributes']['POSITION'])),
                                   skin_data('JOINTS_0'),skin_data('WEIGHTS_0'),strict=True):
            assert max(joint)<2 and sum(value)==255
            head=sum(v for j,v in zip(joint,value) if j==1)
            if name!='Head_Skin' or xyz[1]>=-0.045: assert head==255
            if xyz[1]<=-0.139: assert head==0
            counts['fixed' if head==0 else 'head' if head==255 else 'neck']+=1
        if name=='Head_Skin': assert min(counts['fixed'],counts['neck'],counts['head'])>500
        item['weights']=dict(counts)
        print(name,'joint weights',dict(counts))
        for attr in list(a['attributes'])+['indices']:
            def get(p):return p['indices'] if attr=='indices' else p['attributes'][attr]
            original=src.read(get(a))
            assert original==packed.read(get(b))==exported.read(get(c))
            item['sha256'][attr]=digest(original)
            if attr=='POSITION':item['vertices']=len(original)//12
            if attr=='indices':item['triangles']=len(original)//12
        for i,(k,u,v) in enumerate(zip(a['targets'],b['targets'],c['targets'],strict=True)):
            assert set(u)==set(v)=={'POSITION'}
            original=src.read(k['POSITION'])
            assert original==packed.read(u['POSITION'])==exported.read(v['POSITION'])
            count=sum(x!=0 or y!=0 or z!=0 for x,y,z in struct.iter_unpack('<fff',original))
            item['displaced'][src.names[i]]=count
            item['sha256'][src.names[i]]=digest(original)
            active[i]+=count
        item['active_targets']=sum(n>0 for n in item['displaced'].values())
        item['nonzero_vectors']=sum(item['displaced'].values())
        print(name,item['vertices'],item['triangles'],item['active_targets'],item['nonzero_vectors'])
        report['materials'].append(item)
    assert min(active)>0
    report['nonzero_vectors']=sum(active)
    report['target_counts']=dict(zip(src.names,active))
    for i,(a,b,c) in enumerate(zip(src.data['images'],packed.data['images'],exported.data['images'],strict=True)):
        old=src.block(a['bufferView'])
        new=packed.block(b['bufferView'])
        assert new==exported.block(c['bufferView'])
        assert old==new if i!=2 else dims(new)==[2048,2048]
        report['textures'].append({'index':i,'type':a['mimeType'],'original_dims':dims(old),'packed_dims':dims(new),
                                   'identical':old==new,'original_sha256':digest(old),'packed_sha256':digest(new)})
        print(i,a['mimeType'],dims(old),dims(new),old==new)
    with Path(sys.argv[3]).with_suffix('.audit.json').open('x') as log:
        json.dump(report, log, indent=2)
        log.write('\n')
    print('Exact positions for 6 x 52 targets, 6 sets of base attributes and indices, all 52 active globally.')
    print('Total displaced vectors',sum(active))

if __name__=='__main__':
    if not __debug__: raise RuntimeError('Run without -O for verification')
    main()

"""Check the bundled Prosody export against an independent Blender evaluation.

Run in background Blender with "-- Prosody.gltf Prosody.facetrack" after
the script path. Both files must come from the same bundled Prosody line.
Append "--fitted" to check an export made with "--lip-contact fitted".
"""
from pathlib import Path
import bpy
import json
import numpy as np
import struct
import sys
from mathutils import Euler

sys.dont_write_bytecode = True
args=sys.argv[sys.argv.index('--')+1:]
if len(args) not in (2,3) or args[2:] not in ([],['--fitted']):
    raise SystemExit('Expected -- Prosody.glb Prosody.facetrack [--fitted]')
p, track = (Path(arg).resolve() for arg in args[:2])
fitted=len(args)==3
sys.path.insert(0, str(Path(__file__).resolve().parent))
from check_s11 import Model
if not __debug__: raise RuntimeError('Enable assertions to verify the sample')
source=Model(p)
marker=source.data['animations'][-1].get('extras',{}).get('s11LipContact')
assert marker==('fitted' if fitted else None)
bpy.ops.wm.read_factory_settings(use_empty=True)
scene=bpy.context.scene
scene.render.fps=60
scene.render.fps_base=1.0
assert bpy.ops.import_scene.gltf(filepath=str(p),merge_vertices=False)=={'FINISHED'}

obj,=[o for o in scene.objects if o.type=="MESH" and o.data.shape_keys is not None]
rig,=[o for o in scene.objects if o.type=="ARMATURE"]
keys=obj.data.shape_keys.key_blocks
print("Mesh",len(obj.data.vertices),len(obj.data.polygons),"keys",len(keys),"joints",list(rig.pose.bones.keys()),flush=True)
assert [k.name for k in keys][1:]==source.names
assert len(obj.data.vertices)==32211 and len(obj.data.polygons)==62498
raw=track.read_bytes()
poses=list(struct.iter_unpack('<61f',raw[32+struct.unpack_from('<I',raw,20)[0]:]))
assert len(poses)==96 and len(source.primitives)==6
basis,deltas,blend=[],[],[]
for part in source.primitives:
    a=part['attributes']
    basis.append(np.frombuffer(source.read(a['POSITION']),dtype='<f4').reshape(-1,3))
    deltas.append(np.stack([np.frombuffer(source.read(t['POSITION']),dtype='<f4').reshape(-1,3) for t in part['targets']]))
    def block(key):
        return np.frombuffer(source.block(source.data['accessors'][a[key]]['bufferView']),dtype='u1').reshape(-1,4)
    blend.append(np.sum((block('JOINTS_0')==1)*block('WEIGHTS_0'),axis=1)/255.)
rest=np.concatenate(basis); amount=np.concatenate(blend)[:,None]
delta=np.concatenate(deltas,axis=1).reshape(52,-1)
# Independently reconstruct the fitted weights from the original FTRK
# and decoded geometry. Do not use the exported sampler as an oracle.
upper,lower=[683,718,781,13010,12978],[1288,1320,1368,13601,13569]
def distances(vertices):
    return (vertices[...,upper,1]-vertices[...,lower,1])@np.array([100.,200.,400.,200.,100.])
travel=distances(deltas[0].astype(np.float64))
neutral=distances(basis[0].astype(np.float64))
close,roll,shrug=(source.names.index(k) for k in ('mouthClose','mouthRollLower','mouthShrugLower'))
raw_weights=np.asarray(poses,dtype=np.float64)[:,:52]
expected_weights=raw_weights.copy()
if fitted:
    incoming=raw_weights[:,close]
    # First solve a bound on mouthClose, then on the secondary shrug.
    # Vertices use metres and this reference measures in millimetres.
    minimum=-0.38+1.25*raw_weights[:,roll]
    for slot,limit in [(close,incoming),(shrug,incoming*raw_weights[:,shrug])]:
        deficit=minimum-neutral-expected_weights@travel
        expected_weights[:,slot]-=np.clip(deficit/-travel[slot],0,limit)
    assert np.count_nonzero(expected_weights!=raw_weights)>0
    assert (neutral+expected_weights@travel).min()>-1
orig=np.empty(rest.size,dtype=np.float32)
obj.data.vertices.foreach_get('co',orig)
def coords(v):
    return v.reshape(-1,3)[:,[0,2,1]]*np.array([1,1,-1])
locations=coords(orig)
print("Raw vertex order max error",np.max(abs(locations-rest)), flush=True)
if np.max(abs(locations-rest))>1e-6:
    # Some importers reorder vertices. Match only unambiguous rest positions.
    lookup={}
    for i,pt in enumerate(rest):
        key=tuple(pt); lookup[key]=i if key not in lookup else -1
    mapping=np.array([lookup.get(tuple(p),-1) for p in locations])
else:
    mapping=np.arange(len(rest))
valid=mapping>=0
assert np.sum(valid)>30000
pivot=np.array(source.data["nodes"][2]["translation"])
peak=weight_peak=0.0
for i,pose in enumerate(poses):
    t=min(i,1.58*60)
    scene.frame_set(int(t),subframe=t-int(t))
    weights=expected_weights[i].astype(np.float32)
    weight_peak=max(weight_peak,max(abs(keys[n].value-float(w)) for n,w in zip(source.names,weights,strict=True)))
    dep=bpy.context.evaluated_depsgraph_get()
    evaluated=obj.evaluated_get(dep)
    mesh=evaluated.data
    mesh.vertices.foreach_get('co',orig)
    world=np.array(evaluated.matrix_world)
    evaluated_points=coords(orig.reshape(-1,3)@world[:3,:3].T+world[:3,3])
    expression=rest+(weights@delta).reshape(-1,3)
    rotation=np.array(Euler(pose[52:55],'XYZ').to_matrix())
    expected=expression + amount*((expression-pivot)@rotation.T+pivot-expression)
    error=np.linalg.norm(evaluated_points[valid]-expected[mapping[valid]],axis=1)
    peak=max(peak,float(error.max()))
    if i in (0,19,42,73,95): print("frame",i,"max position (m)",error.max(),"max weight",weight_peak,flush=True)
report=dict(blender=bpy.app.version_string,frames=len(poses),weightChecks=52*len(poses),maxWeightError=weight_peak,
            lipContact=marker or 'source',changedWeights=int(np.count_nonzero(expected_weights!=raw_weights)),
            minimumSourceSeparationMM=float((neutral+raw_weights@travel).min()),
            minimumExportSeparationMM=float((neutral+expected_weights@travel).min()),
            verticesPerFrame=int(valid.sum()),positionChecks=int(valid.sum())*len(poses),maxPositionErrorMeters=peak)
print(json.dumps(report, indent=2))
assert peak<0.00001 and weight_peak<0.00001

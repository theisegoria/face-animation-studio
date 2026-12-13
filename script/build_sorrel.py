# SPDX-License-Identifier: Apache-2.0
"""Rebuild Sorrel, an original unskinned 52-key mesh, with Blender in background mode.

From the checkout root, run:
    blender --background --factory-startup --disable-autoexec --python-exit-code 1 \
      --python script/build_sorrel.py -- build/Sorrel.gltf
Exporting from the Blender mesh directly keeps sparse shape keys and one primitive.
"""
import base64
import json
import struct
import sys
from math import cos, sin, sqrt, pi, exp
from pathlib import Path

import bpy

root = Path(__file__).resolve().parents[1]
names = json.loads((root / "docs/track.schema.json").read_text())["properties"]["channels"]["const"][:52]
positions, colors, faces = [], [], []
deltas = {key: {} for key in names}
landmarks = {}
skin = (213, 123, 83)
cheek = (217, 98, 69)
shadow = (159, 69, 53)
dark = (45, 26, 42)
hair = (22, 48, 66)
cobalt = (31, 78, 93)
gold = (243, 173, 64)
teal = (18, 124, 125)
tau = 2*pi


def lerp(a, b, t):
    return a + t*(b-a)


def mix(a, b, t):
    return tuple(lerp(x, y, t) for x, y in zip(a,b))


def vert(p, color, changes=None, mark=None):
    i = len(positions)
    positions.append(p)
    colors.append(tuple(round(255*max(0,min(1,c/255))**2.2) for c in color)+(255,))
    for key, delta in (changes or {}).items():
        if max(map(abs,delta)) > 1e-7:
            deltas[key][i] = delta
    if mark:
        landmarks[mark] = i
    return i


def patch(cols, rows, build, wrap=False):
    """Create a meridian or ribbon surface with consistent strip topology."""
    previous = []
    for j in range(rows+1):
        row = [build(i/cols,j/rows) for i in range(cols if wrap else cols+1)]
        if previous:
            for i in range(cols):
                k = (i+1)%len(row)
                faces.append((previous[i],previous[k],row[k]))
                faces.append((previous[i],row[k],row[i]))
        previous = row


def ellipse(o, scale, color, changes=None, n=16, m=8, tilt=0):
    def surface(u,v):
        a, b = tau*u, (v-.5)*pi*.992
        x, y, z = scale[0]*sin(a)*cos(b),scale[1]*sin(b),scale[2]*cos(a)*cos(b)
        return vert((o[0]+x*cos(tilt)-y*sin(tilt),o[1]+x*sin(tilt)+y*cos(tilt),o[2]+z),
                    color, changes)
    patch(n,m,surface,True)


def sample(profile,y):
    for a,b in zip(profile,profile[1:]):
        if y<=b[0]:
            return mix(a[1:],b[1:],max(0,(y-a[0])/(b[0]-a[0])))
    return profile[-1][1:]


# Profiles list height, horizontal radius, depth radius and forward offset.
head = [(-.697,.025,.04,.164),(-.68,.154,.19,.143),(-.62,.274,.302,.1),
        (-.515,.398,.402,.058),(-.365,.496,.482,.025),(-.19,.558,.528,.014),
        (-.04,.59,.548,.003),(.11,.598,.542,0),(.29,.586,.534,-.01),
        (.46,.551,.493,-.014),(.61,.475,.422,-.025),(.74,.31,.278,-.036),(.81,.02,.02,-.036)]


def front(x,y):
    rx,rz,z = sample(head,y)
    return z+rz*sqrt(max(0,1-(x/rx)**2))


def jaw(x,y):
    w = max(0,min(1,(-.16-y)/.4))
    return {"jawOpen":(0,-.147*w,-.022*w), "jawForward":(0,0,.071*w),
            "jawLeft":(.069*w,0,0), "jawRight":(-.069*w,0,0)}


def skull(u,v):
    a = tau*u
    y = head[round(v*(len(head)-1))][0]
    rx,rz,z = sample(head,y)
    x,z = rx*sin(a), z+rz*cos(a)
    m = jaw(x,y)
    s = "Left" if x > 0 else "Right"
    cheek_w = exp(-((abs(x)-.354)/.158)**2-((y+.124)/.126)**2)*max(0,cos(a))
    m["cheekPuff"] = (.056*sin(a)*cheek_w,.009*cheek_w,.064*cheek_w)
    m["cheekSquint"+s] = (0,.035*cheek_w,.019*cheek_w)
    m["noseSneer"+s] = (0,.024*cheek_w,.017*cheek_w)
    color = mix(skin,cheek,cheek_w*.82)
    return vert((x,y,z),color,m,"chin" if v==0 and u==0 else None)


patch(44,len(head)-1,skull,True)
# Short neck with a flared high collar and two brass welts.
for profile,color in [
    ([(-.94,.228,.221,-.03),(-.72,.203,.216,-.03),(-.4,.24,.232,-.02)],shadow),
    ([(-1.006,.577,.372,-.05),(-.963,.534,.351,-.045),(-.845,.29,.27,-.036),
      (-.743,.273,.256,-.035)],cobalt),
    ([(-.814,.295,.272,-.036),(-.795,.289,.27,-.036)],gold),
    ([(-.979,.561,.375,-.042),(-.965,.548,.363,-.042)],teal)]:
    def loft(u,v):
        y,rx,rz,z = profile[round(v*(len(profile)-1))]
        return vert((rx*sin(tau*u),y,z+rz*cos(tau*u)),color)
    patch(36,len(profile)-1,loft,True)
ellipse((0,-.908,.282),(.066,.066,.029),gold,n=12,m=6)
ellipse((0,-.908,.306),(.039,.039,.014),teal,n=12,m=6)

# Sculpted asymmetric hair cap. Each meridian travels up from the hairline.
def crown(a,v):
    f = max(0,cos(a))
    base = -.42+.904*f**.78 + .067*sin(a*2)*f
    y = lerp(base,.922,v) + .089*sin(pi*v)*sin(a+.3)
    r = sqrt(max(.00005,1-((y-.2)/.722)**2))
    skull_width, depth, z = sample(head,y)
    offset = .041*v*v
    radius = max(.648*r,skull_width+.032+offset) if y<.81 else .648*r
    return (radius*sin(a)+offset, y, (max(.636*r,depth+.05) if y<.81 else .636*r)*cos(a)-.033)


def cap(u,v):
    a = tau*u
    return vert(crown(a,v),mix(hair,cobalt,.28+v*.22))
patch(48,15,cap,True)

# Sweeping locks with rounded ridges and fine highlight inlays.
def lock(start,end,y0,rise,y1,thickness,width,color):
    def strand(u,v):
        t = u
        a = lerp(start,end,t)
        y = lerp(y0,y1,t)+rise*sin(pi*t)
        swell = (.04+.96*sin(pi*t)**.65)
        across = 2*v-1
        y += across*width*swell
        r = sqrt(max(.065,1-((y-.20)/.745)**2))
        radius = .644*r+thickness*swell*(1-.77*across**2)
        pos = (radius*sin(a)+.07*max(0,y),y,radius*cos(a)-.014)
        tint = .15+.4*(1-abs(across-.21))
        return vert(pos,mix(color,(64,138,140),tint*.24))
    patch(32,6,strand)


lock(-1.49,.41,.06,.224,.61,.069,.101,hair)
lock(-1.44,.66,.265,.236,.476,.077,.083,cobalt)
lock(-1.30,.86,.395,.201,.379,.103,.104,hair)
lock(-1.25,.93,.55,.249,.494,.09,.083,hair)
lock(-.95,1.28,.64,.231,.58,.058,.067,cobalt)
lock(.49,1.54,.56,.048,.066,.054,.079,hair)
lock(.65,1.52,.51,.08,.19,.065,.08,cobalt)
lock(.77,1.5,.62,.053,.294,.062,.06,hair)
for a in (.853,.967):
    # Brass pins crossing the short locks at the temple.
    def pin(u,v):
        angle = a-.16*u+.048*v
        y = .394+.183*u
        r = .645*sqrt(1-((y-.20)/.745)**2)+.067
        return vert((r*sin(angle)+.044,y,r*cos(angle)-.004),gold)
    patch(10,1,pin)

for sign,side in [(-1,"Right"),(1,"Left")]:
    ellipse((.573*sign,-.057,-.03),(.117,.187,.109),skin,tilt=-.21*sign)
    ellipse((.603*sign,-.056,.046),(.065,.116,.041),shadow,tilt=-.21*sign)
    ellipse((.597*sign,-.182,.064),(.057,.06,.043),gold,n=12,m=5)
    ellipse((.597*sign,-.182,.097),(.033,.036,.019),teal,n=12,m=5)
    def eye(u):
        x = sign*(.241+.170*u)
        return x,.054+.018*u,(max(.001,1-u*u))**.71

    def white(u,v):
        x,y,k = eye((2*u-1)*.95)
        k = max(0.001,1-(2*u-1)**2)**.71
        y += k*lerp(-.093,.117,v)
        return vert((x,y,front(x,y)+.018), (253,239,211))
    patch(22,6,white)

    # The iris translates behind the lid. A blink must hide the glint, too.
    def iris(cx,cy,r,depth,tint,mark=None):
        def ring(u,v):
            a = tau*u
            x,y = cx+r*(.005+.995*v)*cos(a),cy+r*(.005+.995*v)*sin(a)
            d = {}
            for name,dx,dy in [("Out",.065*sign,0),("In",-.065*sign,0),("Up",0,.051),("Down",0,-.048)]:
                d["eyeLook"+name+side] = (dx,dy,front(x+dx,y+dy)-front(x,y))
            c = mix(tint,(39,181,168),max(0,-sin(a))*.75) if tint==teal else tint
            return vert((x,y,front(x,y)+depth),c,d,mark if u==0 and v==0 else None)
        patch(20,2,ring,True)
    iris(.227*sign,.052,.078,.031,dark)
    iris(.227*sign,.052,.067,.034,teal)
    iris(.227*sign,.052,.045,.038,(18,21,37),"pupil"+side)
    iris(.227*sign-.021,.079,.017,.042,(255,255,247))
    iris(.227*sign+.019,.032,.006,.042,(248,235,196))

    for top in (False,True):
        def lid(u,v,lash=False):
            w = 2*u-1
            x,y,k = eye(w)
            a = 1 if top else -1
            inner = .087 if top else -.071
            if lash:
                y += (inner+a*(.018 if top else .008)*v)*k
                band,depth = 1,.063 if top else .06
            else:
                y += lerp(inner*k,a*(k*.134+.026),v)
                band = 1-v
                depth = .054-.052*v**6
            lifts = {"eyeBlink":(-.166 if top else .045),
                     "eyeWide":(.028 if top else -.013),
                     "eyeSquint":(-.023 if top else .046)}
            if not top:
                lifts["cheekSquint"] = .018
            d = {}
            for key,h in lifts.items():
                dy = h*band*k
                dz = -.035*band if lash and not top and key=="eyeBlink" else 0
                d[key+side] = (0,dy,front(x,y+dy)-front(x,y)+dz)
            key = ("upperLid" if top else "lowerLid")+side if u==.5 and v==0 and not lash else None
            return vert((x,y,front(x,y)+depth),dark if lash else mix((202,107,75) if top else (218,130,91),skin,v),d,key)
        patch(22,5,lid)
        patch(22,1,lambda u,v:lid(u,v,True))

    def brow(u,v):
        x = sign*(.088+.331*u)
        thickness = .009+.048*(1-u)**.55
        y = .229+.059*sin(u*pi*.95)+.017*u+thickness*(v-.5)
        d = {}
        for key,dy in [("browInnerUp",.116*(1-u)),("browDown"+side,-.085*(1-u*.76)),
                       ("browOuterUp"+side,.11*u)]:
            d[key] = (0,dy,front(x,y+dy)-front(x,y))
        return vert((x,y,front(x,y)+.052),dark,d,"brow"+side if u==.5 and v==0 else None)
    patch(14,1,brow)
    for fx,fy,r in [(.338,-.105,.012),(.386,-.116,.015),(.417,-.09,.01),(.362,-.144,.009)]:
        x = fx*sign
        d = {"cheekPuff":(.027*sign,0,.045),"cheekSquint"+side:(0,.027,.021)}
        ellipse((x,fy,front(x,fy)+.009),(r,r,.007),(124,57,54),d,n=8,m=4)

# A tapered nose with separately raised nostrils.
profile = [(-.16,.045,.016),(-.135,.082,.09),(-.091,.092,.131),(-.045,.060,.085),
           (.074,.035,.025),(.161,.021,.001)]
def nose(u,v):
    w = 2*u-1
    y,r,d = profile[round(v*(len(profile)-1))]
    x = r*w
    side = "Left" if w>0 else "Right"
    factor = abs(w)*max(0,1-abs(y+.1)*5)
    m = {"noseSneer"+side:(.012*w*factor,.056*factor,.015*factor)}
    return vert((x,y,front(x,y)+d*(1-w*w)**.6+.001),mix(skin,(224,104,71),min(1,d*6)),m)
patch(12,len(profile)-1,nose)
for s,side in [(-1,"Right"),(1,"Left")]:
    ellipse((s*.051,-.131,.61),(.022,.011,.02),(100,43,41),{"noseSneer"+side:(s*.009,.042,.015)},n=10,m=4)

# Mouth ribbons share the same horizontal parameter so all lip corners meet.
def mouth(u,v,part):
    w = 2*u-1
    aw = abs(w)
    x = .188*w
    arc = max(.001,1-w*w)**.7
    y0 = -.285+.022*w*w
    upper = .015*arc
    lower = -.015*arc
    mark = None
    depth = .045
    if part in ("upper","lower"):
        is_top = part=="upper"
        k = 0 if is_top else 1
        thick = (.035+.015*exp(-((aw-.29)/.17)**2)-.009*exp(-(w/.14)**2)) if is_top else .047
        y = y0+((upper+thick*v*arc) if is_top else (lower-thick*v*arc))
        tint = mix((154,56,61) if is_top else (212,84,76),skin,v**4*.7)
        depth = .063+.013*sin(v*pi)-.043*v*v
        if u==.5 and v==0: mark=part+"Lip"
    else:
        if part=="teeth":
            k = v*.23
            tint = (255,233,195)
            depth = .053
        elif part=="tongue":
            k = .70+.30*v-.072*(1-w*w)
            tint = (195,63,77)
            depth = .052
            if u==.5 and v==0: mark="tongue"
        else:
            k = v
            tint = (54,19,37)
        y = y0+lerp(upper,lower,k)

    changes = {}
    def shift(name,dx=0,dy=0,dz=0):
        dz += front(x+dx,y+dy)-front(x,y)
        changes[name] = dx,dy,dz
    shift("jawOpen",dx=.013*w*arc,dy=-.193*k*arc-.023*arc,dz=-.014*k*arc)
    shift("jawForward",dz=.058*(.36+.64*k))
    shift("jawLeft",dx=.063*(.4+.6*k))
    shift("jawRight",dx=-.063*(.4+.6*k))
    shift("mouthClose",dy=-lerp(upper,lower,k))
    shift("mouthLeft",dx=.082)
    shift("mouthRight",dx=-.082)
    shift("mouthPucker",dx=-.082*w,dy=-.027*w*w,dz=.082*arc)
    shift("mouthFunnel",dx=-.064*w,dy=(.026-.055*k)*arc,dz=.05*arc)
    if part=="tongue":
        shift("tongueOut",dy=-.114*arc,dz=.154*arc)
    for s,side in [(-1,"Right"),(1,"Left")]:
        influence = max(0,s*w)
        portion = .5+.5*w*s
        shift("mouthSmile"+side,dx=s*.043*influence,dy=.084*influence**1.78)
        shift("mouthFrown"+side,dx=s*.016*influence,dy=-.081*influence**1.75)
        shift("mouthDimple"+side,dx=s*.034*influence,dy=.018*influence,dz=-.016*influence)
        shift("mouthStretch"+side,dx=s*.077*influence,dy=.012*influence)
        shift("mouthPress"+side,dy=.007*portion*arc,dz=.027*portion*arc)
        if part=="lower":
            shift("mouthLowerDown"+side,dy=-.053*arc*portion*v)
        if part=="upper":
            shift("mouthUpperUp"+side,dy=.051*arc*portion*v)
    if part=="lower":
        shift("mouthRollLower",dy=.028*v*arc,dz=-.022*arc)
        shift("mouthShrugLower",dy=.031*v*arc,dz=.032*arc)
    if part=="upper":
        shift("mouthRollUpper",dy=-.026*v*arc,dz=-.026*arc)
        shift("mouthShrugUpper",dy=.039*v*arc,dz=.032*arc)
    return vert((x,y,front(x,y)+depth),tint,changes,mark)


for part,count in [("inside",4),("teeth",1),("tongue",2),("lower",4),("upper",4)]:
    patch(28,count,lambda u,v:mouth(u,v,part))

# Build the actual shape keys in a clean Blender scene. Blender uses Z up.
bpy.ops.wm.read_factory_settings(use_empty=True)
mesh = bpy.data.meshes.new("Sorrel")
mesh.from_pydata([(x,-z,y) for x,y,z in positions],[],faces)
mesh.update()
assert not mesh.validate() and len(mesh.vertices)==len(positions)
obj = bpy.data.objects.new("Sorrel",mesh)
bpy.context.collection.objects.link(obj)
basis = obj.shape_key_add(name="Basis",from_mix=False)
for name,changes in deltas.items():
    assert changes,name
    key = obj.shape_key_add(name=name,from_mix=False)
    for i,(x,y,z) in changes.items():
        v = basis.data[i].co
        key.data[i].co = (v.x+x,v.y-z,v.z+y)

color_layer = mesh.color_attributes.new(name="COLOR_0",type="FLOAT_COLOR",domain="POINT")
for i,rgba in enumerate(colors):
    color_layer.data[i].color = tuple(v/255 for v in rgba)
mesh.calc_loop_triangles()
assert len(mesh.loop_triangles)==len(faces)
assert len(positions)<65535

# The neutral mesh and shape positions are taken from the Blender data blocks.
# Sparse accessors store only nonzero displacements. The base mesh supplies
# colour to one double-sided material. No external image or temporary path.
payload = bytearray()
views,accessors = [],[]


def buffer(values,fmt,target=None):
    payload.extend(b"\0"*((-len(payload))%4))
    start = len(payload)
    for item in values:
        payload.extend(struct.pack("<"+fmt,*item))
    view = {"buffer":0,"byteOffset":start,"byteLength":len(payload)-start}
    if target: view["target"]=target
    views.append(view)
    return len(views)-1


def accessor(**data):
    accessors.append(data)
    return len(accessors)-1


def xyz(v):
    return (v.x,v.z,-v.y)


def bounds(points):
    return {"min":[min(axis) for axis in zip(*points)],"max":[max(axis) for axis in zip(*points)]}


points = [xyz(p.co) for p in mesh.vertices]
position = accessor(bufferView=buffer(points,"fff",34962),componentType=5126,count=len(points),
                    type="VEC3",**bounds(points))
rgba = [tuple(round(x*255) for x in p.color) for p in color_layer.data]
color = accessor(bufferView=buffer(rgba,"BBBB",34962),componentType=5121,count=len(points),
                 normalized=True,type="VEC4")
indices = accessor(bufferView=buffer((t.vertices for t in mesh.loop_triangles),"HHH",34963),
                   componentType=5123,count=3*len(faces),type="SCALAR")
targets = []
for key in mesh.shape_keys.key_blocks[1:]:
    ids = sorted(deltas[key.name])
    values = [xyz(key.data[i].co-basis.data[i].co) for i in ids]
    sparse = {"count":len(ids),
              "indices":{"bufferView":buffer(((i,) for i in ids),"H"),"componentType":5123},
              "values":{"bufferView":buffer(values,"fff")}}
    targets.append({"POSITION":accessor(componentType=5126,type="VEC3",count=len(points),
                                       sparse=sparse,**bounds(values+[(0,0,0)]))})

document = {
    "asset":{"version":"2.0","generator":"Sorrel / Blender shape keys",
             "copyright":"Copyright 2026 Benjamin Haire. Apache-2.0"},
    "scene":0,"scenes":[{"nodes":[0]}],"nodes":[{"name":"Sorrel","mesh":0}],
    "materials":[{"name":"Painted clay","doubleSided":True,
                  "pbrMetallicRoughness":{"baseColorFactor":[1,1,1,1],"metallicFactor":0,"roughnessFactor":.83}}],
    "meshes":[{"name":"Sorrel","weights":[0]*52,"extras":{"targetNames":names,"landmarks":landmarks},
               "primitives":[{"attributes":{"POSITION":position,"COLOR_0":color},"indices":indices,
                              "material":0,"targets":targets}]}],
    "buffers":[{"byteLength":len(payload),
                "uri":"data:application/octet-stream;base64,"+base64.b64encode(payload).decode()}],
    "bufferViews":views,"accessors":accessors}
target = Path(sys.argv[sys.argv.index("--")+1])
assert target.suffix==".gltf" and len(targets)==52
with target.open("x",encoding="utf-8") as output:
    json.dump(document,output,sort_keys=True,separators=(",",":"),allow_nan=False)
print(f"{len(points)} vertices, {len(faces)} triangles, {len(targets)} keys, {target.stat().st_size} bytes")

import bpy, glob, math, sys
full = "--full" in sys.argv
from mathutils import Vector
bpy.ops.object.select_all(action='SELECT')
bpy.ops.object.delete(use_global=False)
bpy.ops.import_scene.gltf(filepath=str(__import__('pathlib').Path(__file__).parent / 'assets/macbook-pro.glb'))
scene=bpy.context.scene
# Remove lower laptop components; upper screen composition only.
for o in scene.objects:
 if not full and o.type=='MESH' and int(o.name.split('_')[1]) < 99:
  o.hide_render=True
# Neutral emission colors (linearized sRGB) with controlled bezel variation.
def lin(x):
 x=x/255
 return x/12.92 if x<.04045 else ((x+.055)/1.055)**2.4
def emission(name, rgb):
 m=bpy.data.materials.new(name);m.use_nodes=True
 n=m.node_tree.nodes;n.clear()
 e=n.new('ShaderNodeEmission');e.inputs[0].default_value=tuple(lin(x) for x in rgb)+(1,)
 out=n.new('ShaderNodeOutputMaterial');m.node_tree.links.new(e.outputs[0],out.inputs[0]);return m
def shade(name, rgb, roughness=.35, metal=.4):
 m=bpy.data.materials.new(name);m.use_nodes=True
 s=m.node_tree.nodes.get('Principled BSDF')
 s.inputs['Base Color'].default_value=tuple(lin(x) for x in rgb)+(1,)
 s.inputs['Metallic'].default_value=metal;s.inputs['Roughness'].default_value=roughness
 return m
rim=shade('Satin anodized dark aluminium',(66,69,75),.34,.78)
bezel=emission('Dark glass bezel',(9,10,12))
panel=emission('Powered off reflective glass',(12,13,16))
# A dark, unlit panel beneath real glossy glass. The room is reflected by
# a small specular component; the panel itself never emits a bright image.
def add_reflection(material, amount, roughness):
 n=material.node_tree.nodes;l=material.node_tree.links
 out=next(o for o in n if o.type=='OUTPUT_MATERIAL')
 base=out.inputs['Surface'].links[0].from_socket
 gloss=n.new('ShaderNodeBsdfGlossy')
 gloss.inputs['Color'].default_value=(.94,.97,1,1)
 gloss.inputs['Roughness'].default_value=roughness
 mix=n.new('ShaderNodeMixShader')
 mix.inputs[0].default_value=amount
 l.new(base,mix.inputs[1]);l.new(gloss.outputs[0],mix.inputs[2])
 l.new(mix.outputs[0],out.inputs['Surface'])
add_reflection(panel,.0013 if full else .0027,.27)
add_reflection(bezel,.0010 if full else .0018,.30)
camera_lens=emission('Camera glass',(13,14,17))
black=emission('Internal black',(7,8,9))
for o in scene.objects:
 if o.type=='MESH' and not o.hide_render and int(o.name.split('_')[1]) >= 99:
  i=int(o.name.split('_')[1]);o.data.materials.clear()
  o.data.materials.append({103:rim, 123:panel, 129:bezel, 107:camera_lens, 109:camera_lens, 113:black,115:black,117:bezel,119:rim,131:rim}.get(i,black))
# Preserve the supplied model's authentic keyboard, trackpad and ports.
# Refinish the large exterior metal pieces to match the space-black lid.
if full:
 chassis=shade('Space black lower chassis',(79,82,88),.34,.73)
 trackpad=shade('Space black trackpad',(60,63,69),.38,.42)
 for o in scene.objects:
  if o.type!='MESH' or not o.name.startswith('Object_'): continue
  i=int(o.name.split('_')[1])
  if i in (16,22,28,40,42,68,70,74,82,88):
   o.data.materials.clear();o.data.materials.append(chassis)
  elif i in (32,48):
   o.data.materials.clear();o.data.materials.append(trackpad)

# Face display dead on (its physical inclination is just over 20 degrees).
normal=Vector((0,-.940,.3412)).normalized()
up=Vector((0,.3412,.940)).normalized()
top=Vector((0,21.0,22.58))
target=top-up*5.25
bpy.ops.object.camera_add(location=target+normal*80)
cam=bpy.context.object;cam.rotation_euler=(-normal).to_track_quat('-Z','Y').to_euler()
cam.data.type='ORTHO';cam.data.ortho_scale=37.8;cam.data.clip_end=200
scene.camera=cam
# Large overhead source, to trace the curved metal perimeter subtly.
def area(name,loc,at,power,size,size_y):
 bpy.ops.object.light_add(type='AREA',location=loc);l=bpy.context.object;l.name=name;l.rotation_euler=(at-l.location).to_track_quat('-Z','Y').to_euler();l.data.energy=power;l.data.shape='RECTANGLE';l.data.size=size;l.data.size_y=size_y
 return l
area('Ceiling key',top+up*10+normal*15,top,2900,33,3)
area('Soft left fill',top+Vector((-16,0,0))+up*5+normal*12,top,500,8,12)
if full:
 base=Vector((0,-2,0))
 # Keep the display in the original dark environment. Restrict additional
 # dim keyboard illumination to lower chassis objects, not glass or lid.
 receivers=bpy.data.collections.new('Lower chassis light receivers')
 scene.collection.children.link(receivers)
 for o in list(scene.objects):
  if o.type=='MESH' and o.name.startswith('Object_') and int(o.name.split('_')[1])<99:
   receivers.objects.link(o)
 lower_lights=[
  area('Keyboard softbox',Vector((-8,-8,24)),base,2550,30,15),
  area('Front chassis fill',Vector((8,-29,12)),base,850,22,10)
 ]
 for light in lower_lights:
  if hasattr(light,'light_linking'):
   light.light_linking.receiver_collection=receivers


# Finite studio geometry: hidden from the camera itself but visible to glossy
# rays. Reproduces reflected windows and softboxes rather than a painted highlight.
from mathutils import Matrix
right=Vector((1,0,0))
def reflector(name,x,y,z,w,h,angle,rgba,strength):
 center=target+right*x+up*y+normal*z
 bpy.ops.mesh.primitive_plane_add(size=2,location=center)
 ob=bpy.context.object;ob.name=name
 orient=Matrix((right,up,normal)).transposed().to_4x4()
 ob.matrix_world=Matrix.Translation(center) @ orient @ Matrix.Rotation(math.radians(angle),4,'Z') @ Matrix.Diagonal((w/2,h/2,1,1))
 ob.visible_camera=False;ob.visible_shadow=False;ob.visible_diffuse=False
 ob.visible_glossy=True;ob.visible_transmission=False
 m=bpy.data.materials.new(name);m.use_nodes=True
 n=m.node_tree.nodes;n.clear();l=m.node_tree.links
 e=n.new('ShaderNodeEmission');e.inputs[0].default_value=rgba
 tc=n.new('ShaderNodeTexCoord');sep=n.new('ShaderNodeSeparateXYZ');l.new(tc.outputs['UV'],sep.inputs[0])
 borders=[]
 for axis in ['X','Y']:
  invert=n.new('ShaderNodeMath');invert.operation='SUBTRACT';invert.inputs[0].default_value=1;l.new(sep.outputs[axis],invert.inputs[1])
  minimum=n.new('ShaderNodeMath');minimum.operation='MINIMUM';l.new(sep.outputs[axis],minimum.inputs[0]);l.new(invert.outputs[0],minimum.inputs[1])
  ramp=n.new('ShaderNodeMapRange');ramp.interpolation_type='SMOOTHERSTEP';ramp.clamp=True;ramp.inputs['From Min'].default_value=0;ramp.inputs['From Max'].default_value=.17
  l.new(minimum.outputs[0],ramp.inputs['Value'])
  borders.append(ramp.outputs['Result'])
 mult=n.new('ShaderNodeMath');mult.operation='MULTIPLY';l.new(borders[0],mult.inputs[0]);l.new(borders[1],mult.inputs[1])
 value=n.new('ShaderNodeMath');value.operation='MULTIPLY';value.inputs[1].default_value=strength;l.new(mult.outputs[0],value.inputs[0]);l.new(value.outputs[0],e.inputs['Strength'])
 out=n.new('ShaderNodeOutputMaterial');l.new(e.outputs[0],out.inputs['Surface']);ob.data.materials.append(m)
# Broad window light on the left (two softly separated panes), and a vertical
# architectural reflection on the right, with a much dimmer fill.
reflector('Studio window left',-13.0,5.0,12,8.0,10.5,-11,(.80,.88,1.0,1),.83)
reflector('Studio window right',-5.0,6.6,12,6.0,10.0,-11,(.80,.88,1.0,1),.56)
reflector('Right wall strip',14.0,3.4,16,3.0,12.0,8,(.75,.84,.96,1),.47)
reflector('High ceiling bounce',2.0,10.0,19,30,2.1,0,(.86,.91,1.0,1),1.35)

# Fade each actual model material into the exact page background by camera Y.
# This bakes the same smooth fade into the fallback image, not a CSS alpha mask.
page=tuple(lin(x) for x in (8,9,11))+(1,)
for m in (() if full else (rim,bezel,panel,camera_lens,black)):
 n=m.node_tree.nodes; l=m.node_tree.links
 out=next(o for o in n if o.type=='OUTPUT_MATERIAL')
 surface=out.inputs['Surface'].links[0].from_socket
 tc=n.new('ShaderNodeTexCoord'); sep=n.new('ShaderNodeSeparateXYZ')
 l.new(tc.outputs['Window'],sep.inputs[0])
 fade=n.new('ShaderNodeMapRange');fade.interpolation_type='SMOOTHERSTEP';fade.clamp=True
 fade.inputs['From Min'].default_value=.04;fade.inputs['From Max'].default_value=.87
 l.new(sep.outputs['Y'],fade.inputs['Value'])
 bg=n.new('ShaderNodeEmission');bg.inputs[0].default_value=page
 mix=n.new('ShaderNodeMixShader')
 l.new(fade.outputs['Result'],mix.inputs[0]);l.new(bg.outputs[0],mix.inputs[1]);l.new(surface,mix.inputs[2])
 l.new(mix.outputs[0],out.inputs['Surface'])
scene.world.use_nodes=True
scene.world.node_tree.nodes.get('Background').inputs[0].default_value=page
scene.world.node_tree.nodes.get('Background').inputs[1].default_value=1

scene.render.engine='CYCLES';scene.cycles.samples=64;scene.cycles.use_denoising=False
scene.render.resolution_x=2200;scene.render.resolution_y=740;scene.render.resolution_percentage=100
if full:
 # Extend the same orthographic crop downwards without altering the top
 # edge, projected scale, center, or angle of the open display.
 full_height=2100
 cam.location -= up * (37.8*(full_height-740)/(2*2200))
 scene.render.resolution_y=full_height
 scene.render.resolution_percentage=70
 scene.cycles.samples=48
scene.render.film_transparent=True
scene.render.dither_intensity=1.0
scene.view_settings.view_transform='Standard'
scene.view_settings.look='None';scene.view_settings.exposure=0;scene.view_settings.gamma=1
scene.render.image_settings.file_format='PNG';scene.render.image_settings.color_mode='RGBA'
scene.render.filepath=str(__import__('pathlib').Path(__file__).parent / ('assets/macbook-full.png' if full else 'assets/display.png'))
if '--render' in sys.argv: bpy.ops.render.render(write_still=True)
if full: sys.exit(0)

# Camera-space vertices and normals, grouped by the original mesh material.
import array, pathlib
bpy.context.view_layer.update()
inverse=cam.matrix_world.inverted()
limits=(cam.data.ortho_scale/2,cam.data.ortho_scale/2*740/2200)
data=array.array('f')
for o in scene.objects:
 if o.type!='MESH' or o.hide_render or not o.name.startswith('Object_'): continue
 i=int(o.name.split('_')[1])
 kind={103:1,123:2,129:3,107:4,109:4,113:0,115:0,117:3,119:1,131:1}.get(i,0)
 transform=inverse @ o.matrix_world
 nt=transform.to_3x3().inverted().transposed()
 o.data.calc_loop_triangles()
 for tri in o.data.loop_triangles:
  ps=[transform @ o.data.vertices[v].co for v in tri.vertices]
  if all(p.y < -limits[1]-.1 for p in ps) or all(p.y > limits[1]+.1 for p in ps): continue
  for v,p in zip(tri.vertices,ps):
   n=(nt @ o.data.vertices[v].normal).normalized()
   data.extend((p.x,p.y,-p.z-80,n.x,n.y,n.z,kind))
out=pathlib.Path(__file__).parent / 'assets/display-mesh.bin'
out.write_bytes(data.tobytes())
print('Mesh data:',len(data)//7,'vertices',out.stat().st_size,'bytes')

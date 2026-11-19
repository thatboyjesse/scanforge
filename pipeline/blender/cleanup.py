"""Clean up a raw scan and export a web-ready GLB, plus optional turntable frames.

Run headless:
    blender --background --python cleanup.py -- \
        --input model.usdz --output model.glb --target-tris 100000 \
        --previews frames/ --stats stats.json

Steps: import -> join meshes -> [--remove-base: cut away floor/turntable] -> drop floating debris -> merge duplicate verts ->
decimate to a triangle budget -> [--size: rescale to real size] -> sit on the ground, centred -> export GLB ->
render turntable frames (transparent PNG) -> write JSON stats.
"""

import argparse
import json
import math
import os
import sys

import bmesh
import bpy
from mathutils import Matrix, Vector


def parse_args():
    argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--input", required=True, help=".usdz/.usd/.obj/.glb from reconstruction")
    p.add_argument("--output", required=True, help="output .glb path")
    p.add_argument("--target-tris", type=int, default=100_000)
    p.add_argument("--island-ratio", type=float, default=0.02,
                   help="drop disconnected pieces smaller than this fraction of the largest piece")
    p.add_argument("--remove-base", action="store_true",
                   help="cut away a floor/turntable the product was scanned on (experimental: can cut into "
                        "the product when the floor wraps around it, so check the result)")
    p.add_argument("--size", type=float,
                   help="real longest side in metres; rescale the model to match (video scans often get scale wrong)")
    p.add_argument("--previews", help="folder for turntable PNG frames (skipped if omitted)")
    p.add_argument("--frames", type=int, default=36)
    p.add_argument("--resolution", type=int, default=1024)
    p.add_argument("--stats", help="write JSON stats to this file")
    return p.parse_args(argv)


def import_model(path):
    ext = os.path.splitext(path)[1].lower()
    if ext in (".usdz", ".usd", ".usda", ".usdc"):
        bpy.ops.wm.usd_import(filepath=path)
    elif ext == ".obj":
        bpy.ops.wm.obj_import(filepath=path)
    elif ext in (".glb", ".gltf"):
        bpy.ops.import_scene.gltf(filepath=path)
    else:
        raise SystemExit(f"Unsupported input format: {ext}")
    meshes = [o for o in bpy.context.scene.objects if o.type == "MESH"]
    if not meshes:
        raise SystemExit("No mesh found in input")
    return meshes


def join_meshes(meshes):
    bpy.ops.object.select_all(action="DESELECT")
    for o in meshes:
        o.select_set(True)
    bpy.context.view_layer.objects.active = meshes[0]
    bpy.ops.object.parent_clear(type="CLEAR_KEEP_TRANSFORM")
    if len(meshes) > 1:
        bpy.ops.object.join()
    obj = bpy.context.view_layer.objects.active
    bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
    for o in list(bpy.context.scene.objects):
        if o is not obj:
            bpy.data.objects.remove(o, do_unlink=True)
    obj.name = "Product"
    return obj


def triangle_count(obj):
    return sum(len(p.vertices) - 2 for p in obj.data.polygons)


def find_islands(bm):
    """Groups of faces connected by edges."""
    remaining = set(bm.faces)
    islands = []
    while remaining:
        seed = remaining.pop()
        stack, island = [seed], [seed]
        while stack:
            face = stack.pop()
            for edge in face.edges:
                for linked in edge.link_faces:
                    if linked in remaining:
                        remaining.remove(linked)
                        stack.append(linked)
                        island.append(linked)
        islands.append(island)
    return islands


def remove_debris(obj, island_ratio):
    """Delete small disconnected islands (floating bits of background/turntable)."""
    bm = bmesh.new()
    bm.from_mesh(obj.data)
    bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=1e-5)

    islands = find_islands(bm)
    removed = 0
    if len(islands) > 1:
        largest = max(len(i) for i in islands)
        doomed = [f for i in islands if len(i) < largest * island_ratio for f in i]
        removed = sum(1 for i in islands if len(i) < largest * island_ratio)
        if doomed:
            bmesh.ops.delete(bm, geom=doomed, context="FACES")
            loose = [v for v in bm.verts if not v.link_faces]
            bmesh.ops.delete(bm, geom=loose, context="VERTS")

    bm.normal_update()
    bm.to_mesh(obj.data)
    bm.free()
    obj.data.update()
    return removed


def find_support_cut(faces, bins=100, jump=3.0, min_kept=0.2):
    """Height where the product meets a floor or turntable it was scanned on, or None.

    Without depth data Object Capture often keeps the surface under the product, joined to it,
    so remove_debris can't drop it. Slice the mesh by height and walk down from the top: a
    support shows up as a cross-section that is suddenly several times wider than the slices
    just above it. Products that widen gradually (vases, bottles) never jump like that.
    """
    coords = [v.co for v in {v for f in faces for v in f.verts}]
    zs = [c.z for c in coords]
    lo, hi = min(zs), max(zs)
    step = (hi - lo) / bins
    if step <= 0:
        return None

    slices = [[] for _ in range(bins)]
    for c in coords:
        slices[min(bins - 1, int((c.z - lo) / step))].append(c)

    def area(points):
        # Robust XY footprint: ignore the outer 5% so stray faces don't inflate it.
        if len(points) < 3:
            return 0.0
        xs = sorted(p.x for p in points)
        ys = sorted(p.y for p in points)
        k = len(points) // 20
        return (xs[-1 - k] - xs[k]) * (ys[-1 - k] - ys[k])

    areas = [area(s) for s in slices]
    for i in range(bins - 4, -1, -1):
        if (hi - (lo + (i + 1) * step)) < min_kept * (hi - lo):
            continue  # leave the top of the product (domes, caps) alone
        above = sorted(areas[i + 1:i + 4])[1]
        if above > 0 and areas[i] >= jump * above:
            return lo + (i + 1) * step
    return None


def remove_support(obj):
    """Cut away the floor/turntable under the product. Returns the cut height above the old base, or None."""
    bm = bmesh.new()
    bm.from_mesh(obj.data)
    bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=1e-5)

    # Product + support form the largest piece; look only at that so floaters (bits of wall
    # or ceiling) can't move the search.
    islands = find_islands(bm)
    main = max(islands, key=len)
    bm.normal_update()
    cut = find_support_cut(main)
    if cut is None:
        bm.free()
        return None
    main_coords = [v.co.copy() for v in {v for f in main for v in f.verts}]
    base = min(c.z for c in main_coords)

    # With the support gone, anything separate from the product is background: drop pieces
    # lying outside the product's bounding box (plus a 10% margin).
    product = [c for c in main_coords if c.z >= cut]
    lo = Vector([min(c[i] for c in product) for i in range(3)])
    hi = Vector([max(c[i] for c in product) for i in range(3)])
    margin = (hi - lo) * 0.1
    lo, hi = lo - margin, hi + margin

    def outside(island):
        pts = [v.co for f in island for v in f.verts]
        return any(max(p[i] for p in pts) < lo[i] or min(p[i] for p in pts) > hi[i] for i in range(3))

    stray = [f for island in islands if island is not main and outside(island) for f in island]
    if stray:
        bmesh.ops.delete(bm, geom=stray, context="FACES")

    # Slice exactly at the cut so the base is flat, drop everything below, then cap the opening.
    geom = bm.verts[:] + bm.edges[:] + bm.faces[:]
    bmesh.ops.bisect_plane(bm, geom=geom, dist=1e-6, plane_co=(0, 0, cut), plane_no=(0, 0, 1), clear_inner=True)
    bmesh.ops.delete(bm, geom=[v for v in bm.verts if not v.link_faces], context="VERTS")
    rim = [e for e in bm.edges if e.is_boundary and all(abs(v.co.z - cut) < 1e-4 for v in e.verts)]
    if rim:
        bmesh.ops.holes_fill(bm, edges=rim, sides=0)
    bm.normal_update()
    bm.to_mesh(obj.data)
    bm.free()
    obj.data.update()
    return cut - base


def decimate(obj, target_tris):
    tris = triangle_count(obj)
    if tris <= target_tris:
        return
    mod = obj.modifiers.new("Decimate", "DECIMATE")
    mod.ratio = target_tris / tris
    mod.use_collapse_triangulate = True
    bpy.context.view_layer.objects.active = obj
    bpy.ops.object.modifier_apply(modifier=mod.name)


def rescale(obj, longest):
    """Scale the mesh so its longest side is `longest` metres. Returns the factor applied."""
    coords = [v.co for v in obj.data.vertices]
    current = max(max(c[i] for c in coords) - min(c[i] for c in coords) for i in range(3))
    if current <= 0:
        return 1.0
    factor = longest / current
    obj.data.transform(Matrix.Scale(factor, 4))
    obj.data.update()
    return factor


def ground_and_center(obj):
    """Put the base on z=0 and centre the footprint on the origin. Returns size in metres."""
    coords = [v.co for v in obj.data.vertices]
    lo = Vector((min(c.x for c in coords), min(c.y for c in coords), min(c.z for c in coords)))
    hi = Vector((max(c.x for c in coords), max(c.y for c in coords), max(c.z for c in coords)))
    offset = Vector(((lo.x + hi.x) / 2, (lo.y + hi.y) / 2, lo.z))
    obj.data.transform(Matrix.Translation(-offset))
    obj.data.update()
    return hi - lo


def export_glb(path):
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    bpy.ops.export_scene.gltf(
        filepath=path,
        export_format="GLB",
        export_yup=True,
        export_apply=True,
        export_materials="EXPORT",
    )


def set_render_engine(scene):
    # Eevee's identifier changed between Blender versions.
    for engine in ("BLENDER_EEVEE_NEXT", "BLENDER_EEVEE"):
        try:
            scene.render.engine = engine
            return
        except TypeError:
            continue


def render_turntable(obj, size, folder, frames, resolution):
    os.makedirs(folder, exist_ok=True)
    scene = bpy.context.scene
    set_render_engine(scene)
    scene.render.resolution_x = scene.render.resolution_y = resolution
    scene.render.film_transparent = True
    scene.render.image_settings.file_format = "PNG"
    scene.render.image_settings.color_mode = "RGBA"
    # Scan textures already contain real lighting; keep colours as captured.
    scene.view_settings.view_transform = "Standard"

    world = bpy.data.worlds.new("Studio")
    # Blender 5.x creates world node trees by default and deprecates use_nodes.
    if world.node_tree is None:
        world.use_nodes = True
    world.node_tree.nodes["Background"].inputs["Color"].default_value = (1, 1, 1, 1)
    world.node_tree.nodes["Background"].inputs["Strength"].default_value = 1.0
    scene.world = world

    cam_data = bpy.data.cameras.new("Camera")
    cam = bpy.data.objects.new("Camera", cam_data)
    scene.collection.objects.link(cam)
    scene.camera = cam

    target = Vector((0, 0, size.z / 2))
    radius = max(size.length / 2, 1e-3)
    half_fov = min(cam_data.angle_x, cam_data.angle_y) / 2
    distance = radius / math.sin(half_fov) * 1.1
    elevation = math.radians(20)
    cam.location = target + Vector((0, -distance * math.cos(elevation), distance * math.sin(elevation)))
    cam.rotation_euler = (target - cam.location).to_track_quat("-Z", "Y").to_euler()
    cam_data.clip_start = distance / 100
    cam_data.clip_end = distance * 10

    for i in range(frames):
        obj.rotation_euler = (0, 0, 2 * math.pi * i / frames)
        scene.render.filepath = os.path.join(folder, f"frame_{i:03d}.png")
        bpy.ops.render.render(write_still=True)
    obj.rotation_euler = (0, 0, 0)


def main():
    args = parse_args()
    bpy.ops.wm.read_factory_settings(use_empty=True)

    obj = join_meshes(import_model(args.input))
    tris_in = triangle_count(obj)
    support_cut = remove_support(obj) if args.remove_base else None
    islands_removed = remove_debris(obj, args.island_ratio)
    decimate(obj, args.target_tris)
    scale_factor = rescale(obj, args.size) if args.size else None
    size = ground_and_center(obj)
    export_glb(args.output)

    if args.previews:
        render_turntable(obj, size, args.previews, args.frames, args.resolution)

    stats = {
        "trianglesIn": tris_in,
        "trianglesOut": triangle_count(obj),
        "islandsRemoved": islands_removed,
        # Height of floor/turntable cut from under the product (metres), or null if none found.
        "supportRemovedMeters": None if support_cut is None else round(support_cut, 4),
        # Factor applied to match --size (e.g. 0.29 = reconstruction was 3.4x too big), or null.
        "scaleFactor": None if scale_factor is None else round(scale_factor, 4),
        # Blender is Z-up; report as width (x), depth (y), height (z) in metres.
        "sizeMeters": {"x": round(size.x, 4), "y": round(size.y, 4), "z": round(size.z, 4)},
        "materials": len(obj.data.materials),
        "textures": len([img for img in bpy.data.images if img.size[0] > 0]),
    }
    if args.stats:
        with open(args.stats, "w") as f:
            json.dump(stats, f, indent=2)
    print("SCANFORGE_STATS " + json.dumps(stats))


if __name__ == "__main__":
    main()

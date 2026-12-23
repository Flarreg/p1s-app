// Tests for the C interface, run on Linux against the system OCCT:
//   cad/kernel/test.sh
#define _USE_MATH_DEFINES
#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif
#include "cad_kernel.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

static int failures = 0;
#define CHECK(cond, ...)                                  \
    do {                                                  \
        if (!(cond)) {                                    \
            printf("FAIL %s:%d: ", __FILE__, __LINE__);   \
            printf(__VA_ARGS__);                          \
            printf(" (%s)\n", cad_last_error());          \
            failures++;                                   \
        }                                                 \
    } while (0)
#define NEAR(a, b, tol) (fabs((a) - (b)) <= (tol))

static CadPlane xy = {{0, 0, 0}, {1, 0, 0}, {0, 0, 1}};

static CadShape *rect_with_hole(void) {
    CadSegment s[5] = {0};
    double pts[4][2] = {{0, 0}, {40, 0}, {40, 20}, {0, 20}};
    for (int i = 0; i < 4; i++) {
        s[i].kind = CAD_LINE;
        s[i].a[0] = pts[i][0];
        s[i].a[1] = pts[i][1];
        s[i].b[0] = pts[(i + 1) % 4][0];
        s[i].b[1] = pts[(i + 1) % 4][1];
    }
    // Clockwise hole as a full turn the other way.
    s[4].kind = CAD_ARC;
    s[4].center[0] = 10;
    s[4].center[1] = 10;
    s[4].radius = 4;
    s[4].start = 0;
    s[4].sweep = -2 * M_PI;
    int32_t sizes[2] = {4, 1};
    return cad_face(&xy, s, sizes, 2);
}

int main(void) {
    CadProperties p;

    CadShape *face = rect_with_hole();
    CHECK(face, "face");
    double up[3] = {0, 0, 1};
    CadShape *plate = cad_extrude(face, up, 10, 0, 0);
    CHECK(plate && cad_solid_count(plate) == 1, "extrude");
    cad_properties(plate, &p);
    CHECK(NEAR(p.volume, (800 - M_PI * 16) * 10, 0.01), "plate volume %f", p.volume);
    CHECK(cad_face_count(plate) == 7, "faces %d", cad_face_count(plate));

    CadShape *both = cad_extrude(face, up, 5, 5, 0);
    cad_properties(both, &p);
    CHECK(NEAR(p.bbox_min[2], -5, 1e-6) && NEAR(p.bbox_max[2], 5, 1e-6), "symmetric extrude");

    CadShape *taper = cad_extrude(face, up, 10, 0, 5 * M_PI / 180);
    CHECK(taper, "taper");
    if (taper) {
        cad_properties(taper, &p);
        CHECK(p.volume < (800 - M_PI * 16) * 10 && p.volume > 4000, "taper volume %f", p.volume);
    }

    // Fillet the four vertical outer edges.
    int32_t verticals[8], nv = 0;
    for (int e = 1; e <= cad_edge_count(plate); e++) {
        CadEdgeInfo ei;
        if (cad_edge_info(plate, e, &ei) && ei.kind == 0 && !ei.seam && fabs(ei.tangent[2]) > 0.99) verticals[nv++] = e;
    }
    CHECK(nv == 4, "vertical edges %d", nv);
    CadShape *rounded = cad_fillet(plate, verticals, nv, 3, 0);
    CHECK(rounded, "fillet");
    if (rounded) {
        cad_properties(rounded, &p);
        double removed = 4 * (9 - M_PI * 9 / 4) * 10;
        CHECK(NEAR(p.volume, (800 - M_PI * 16) * 10 - removed, 0.05), "fillet volume %f", p.volume);
    }
    CadShape *var = cad_fillet(plate, verticals, 1, 2, 5);
    CHECK(var, "variable fillet");
    CadShape *ch = cad_chamfer(plate, verticals, nv, 2, 0);
    CHECK(ch, "chamfer");
    CadShape *ch2 = cad_chamfer(plate, verticals, 1, 2, 4);
    CHECK(ch2, "asymmetric chamfer");

    // Shell from the top face.
    int32_t top = 0;
    for (int f = 1; f <= cad_face_count(plate); f++) {
        CadFaceInfo fi;
        if (cad_face_info(plate, f, &fi) && fi.planar && fi.normal[2] > 0.99 && NEAR(fi.centroid[2], 10, 1e-6)) top = f;
    }
    CHECK(top > 0, "top face");
    CadShape *box = cad_box((double[3]){0, 0, 0}, 30, 20, 15);
    int32_t boxtop = 0;
    for (int f = 1; f <= cad_face_count(box); f++) {
        CadFaceInfo fi;
        if (cad_face_info(box, f, &fi) && fi.normal[2] > 0.99) boxtop = f;
    }
    CadShape *cup = cad_shell(box, &boxtop, 1, 2);
    CHECK(cup, "shell");
    if (cup) {
        cad_properties(cup, &p);
        CHECK(NEAR(p.volume, 30 * 20 * 15 - 26 * 16 * 13, 0.5), "shell volume %f", p.volume);
    }

    // Holes: through, counterbored, blind with a tip.
    CadShape *h1 = cad_hole(box, (double[3]){5, 5, 15}, (double[3]){0, 0, -1}, 3, 0, 6, 3, 0, 0, 0);
    CHECK(h1, "counterbore hole");
    if (h1) {
        cad_properties(h1, &p);
        double expect = 9000 - M_PI * 1.5 * 1.5 * 12 - M_PI * 9 * 3;
        CHECK(NEAR(p.volume, expect, 0.5), "hole volume %f vs %f", p.volume, expect);
    }
    CadShape *h2 = cad_hole(box, (double[3]){15, 10, 15}, (double[3]){0, 0, -1}, 5, 8, 0, 0, 10, M_PI / 2, 118 * M_PI / 180);
    CHECK(h2, "countersunk blind hole");
    CadShape *tool = cad_hole_tool((double[3]){0, 0, 0}, (double[3]){0, 0, -1}, 4, 10, 0, 0, 0, 0, 0, 0);
    CHECK(tool, "hole tool");
    if (tool) {
        cad_properties(tool, &p);
        CHECK(NEAR(p.volume, M_PI * 4 * 10.01, 0.05), "hole tool volume %f", p.volume);
        CHECK(NEAR(p.bbox_min[2], -10, 0.02), "hole tool goes down %f", p.bbox_min[2]);
        cad_free(tool);
    }

    // Revolve a rectangle into a ring.
    CadSegment r[4] = {0};
    double rp[4][2] = {{10, 0}, {15, 0}, {15, 5}, {10, 5}};
    for (int i = 0; i < 4; i++) {
        r[i].kind = CAD_LINE;
        r[i].a[0] = rp[i][0];
        r[i].a[1] = rp[i][1];
        r[i].b[0] = rp[(i + 1) % 4][0];
        r[i].b[1] = rp[(i + 1) % 4][1];
    }
    int32_t four = 4;
    CadShape *rf = cad_face(&xy, r, &four, 1);
    CadShape *ring = cad_revolve(rf, (double[3]){0, 0, 0}, (double[3]){0, 1, 0}, 2 * M_PI);
    CHECK(ring, "revolve");
    if (ring) {
        cad_properties(ring, &p);
        CHECK(NEAR(p.volume, M_PI * (225 - 100) * 5, 0.5), "ring volume %f", p.volume);
    }

    // Sweep a circle along an L path, loft square to circle.
    CadPlane xz = {{0, 0, 0}, {1, 0, 0}, {0, -1, 0}};
    CadSegment path[2] = {0};
    path[0].kind = CAD_LINE;
    path[0].b[1] = 50;
    path[1].kind = CAD_LINE;
    path[1].a[1] = 50;
    path[1].b[0] = 30;
    path[1].b[1] = 50;
    CadShape *pw = cad_wire(&xz, path, 2);
    CHECK(pw, "path");
    CadSegment circ = {0};
    circ.kind = CAD_CIRCLE;
    circ.radius = 3;
    int32_t one = 1;
    CadShape *disc = cad_face(&xy, &circ, &one, 1);
    CadShape *pipe = cad_sweep(disc, pw, 0);
    CHECK(pipe && cad_solid_count(pipe) == 1, "sweep");
    CadShape *pipe2 = cad_sweep(disc, pw, 1);
    CHECK(pipe2, "sweep frenet");

    CadPlane high = {{0, 0, 30}, {1, 0, 0}, {0, 0, 1}};
    CadSegment sq[4] = {0};
    double sp[4][2] = {{-10, -10}, {10, -10}, {10, 10}, {-10, 10}};
    for (int i = 0; i < 4; i++) {
        sq[i].kind = CAD_LINE;
        sq[i].a[0] = sp[i][0];
        sq[i].a[1] = sp[i][1];
        sq[i].b[0] = sp[(i + 1) % 4][0];
        sq[i].b[1] = sp[(i + 1) % 4][1];
    }
    CadShape *sqf = cad_face(&xy, sq, &four, 1);
    CadSegment c2 = {0};
    c2.kind = CAD_CIRCLE;
    c2.radius = 6;
    CadShape *cf = cad_face(&high, &c2, &one, 1);
    const CadShape *secs[2] = {sqf, cf};
    CadShape *loft = cad_loft(secs, 2, 1, 0);
    CHECK(loft && cad_solid_count(loft) == 1, "loft");

    // Booleans, mirror, transform, pattern-style copies.
    CadShape *cyl = cad_cylinder((double[3]){15, 10, -1}, up, 4, 20);
    CadShape *cut = cad_boolean(box, cyl, CAD_CUT);
    CHECK(cut, "cut");
    cad_properties(cut, &p);
    CHECK(NEAR(p.volume, 9000 - M_PI * 16 * 15, 0.5), "cut volume %f", p.volume);
    CadShape *mir = cad_mirror(box, (double[3]){0, 0, 0}, (double[3]){1, 0, 0});
    cad_properties(mir, &p);
    CHECK(NEAR(p.bbox_min[0], -30, 1e-6), "mirror %f", p.bbox_min[0]);
    double m[12] = {1, 0, 0, 100, 0, 1, 0, 0, 0, 0, 1, 0};
    CadShape *moved = cad_transform(box, m);
    CadShape *both_boxes = cad_boolean(box, moved, CAD_FUSE);
    CHECK(cad_solid_count(both_boxes) == 2, "two bodies %d", cad_solid_count(both_boxes));

    // Section and split.
    CadShape *half = cad_section_cut(box, (double[3]){15, 0, 0}, (double[3]){1, 0, 0});
    cad_properties(half, &p);
    CHECK(NEAR(p.volume, 4500, 0.1), "section %f", p.volume);
    CadShape *halves = cad_split(box, (double[3]){10, 0, 0}, (double[3]){1, 0, 0});
    CHECK(cad_solid_count(halves) == 2, "split");
    CadShape *curves = cad_section_curves(box, (double[3]){0, 0, 5}, up);
    CHECK(curves && cad_edge_count(curves) == 4, "section curves");

    // Push/pull the top face.
    CadShape *taller = cad_offset_face(box, boxtop, 5);
    cad_properties(taller, &p);
    CHECK(NEAR(p.bbox_max[2], 20, 1e-6) && NEAR(p.volume, 12000, 0.1), "push %f", p.volume);
    CadShape *shorter = cad_offset_face(box, boxtop, -5);
    cad_properties(shorter, &p);
    CHECK(NEAR(p.volume, 6000, 0.1), "pull %f", p.volume);

    // Mesh with face and edge ids.
    CadMesh *mesh = cad_mesh(rounded ? rounded : plate, 0.05, 0.3);
    CHECK(mesh && mesh->triangle_count > 20, "mesh");
    if (mesh) {
        int bad = 0;
        for (int i = 0; i < mesh->triangle_count; i++)
            if (mesh->triangle_face[i] < 1 || mesh->triangle_face[i] > cad_face_count(rounded ? rounded : plate)) bad++;
        CHECK(!bad, "triangle faces");
        CHECK(mesh->edge_starts[mesh->edge_count] == mesh->edge_point_count, "edge offsets");
        cad_mesh_free(mesh);
    }

    // Distance and files.
    CadShape *pt = cad_point((double[3]){0, 0, 50});
    double a[3], b[3];
    double d = cad_distance(box, pt, a, b);
    CHECK(NEAR(d, 35, 1e-6), "distance %f", d);
    const CadShape *out[2] = {plate, ring};
    const char *names[2] = {"Plate", "Ring"};
    CHECK(cad_write_step(out, names, 2, "/tmp/cad_test.step"), "step write");
    CadShape *back = cad_read_step("/tmp/cad_test.step");
    CHECK(back && cad_solid_count(back) == 2, "step read");
    CHECK(cad_write_stl(plate, "/tmp/cad_test.stl", 0.05), "stl");
    CHECK(cad_write_brep(plate, "/tmp/cad_test.brep") && cad_read_brep("/tmp/cad_test.brep"), "brep");

    // Drawing views: a 30x20x15 box seen from the front shows a 30x15 rectangle.
    CadDrawing *dv = cad_hlr(box, (double[3]){0, 1, 0}, (double[3]){0, 0, 1}, 0.05, 1);
    CHECK(dv && dv->visible_count >= 4, "front view lines %d", dv ? dv->visible_count : -1);
    if (dv) {
        double lo[2] = {1e9, 1e9}, hi[2] = {-1e9, -1e9};
        for (int i = 0; i < dv->starts[dv->visible_count]; i++)
            for (int k = 0; k < 2; k++) {
                double v = dv->points[2 * i + k];
                if (v < lo[k]) lo[k] = v;
                if (v > hi[k]) hi[k] = v;
            }
        CHECK(NEAR(hi[0] - lo[0], 30, 1e-6) && NEAR(hi[1] - lo[1], 15, 1e-6), "front view size %f x %f", hi[0] - lo[0], hi[1] - lo[1]);
        CHECK(dv->starts[dv->visible_count + dv->hidden_count] == dv->point_count, "drawing offsets");
        cad_drawing_free(dv);
    }
    CadDrawing *iso = cad_hlr(ring, (double[3]){-1, 1, -1}, (double[3]){0, 0, 1}, 0.05, 1);
    CHECK(iso && iso->hidden_count > 0, "iso view has hidden lines");
    cad_drawing_free(iso);

    // Surfaces: six box faces sewn back together make a solid of the same volume.
    {
        int nf = cad_face_count(box);
        const CadShape *faces[6];
        CadShape *own[6];
        for (int i = 0; i < nf && i < 6; i++) { own[i] = cad_sub_face(box, i + 1); faces[i] = own[i]; }
        CHECK(cad_is_surface(own[0]) && !cad_is_surface(box), "surface test");
        CadShape *sewn = cad_sew(faces, 6, 1e-3, 1);
        CHECK(sewn && cad_solid_count(sewn) == 1, "sew to solid");
        if (sewn) {
            cad_properties(sewn, &p);
            CHECK(NEAR(p.volume, 30 * 20 * 15, 1e-3), "sewn volume %f", p.volume);
        }
        // Patch: the four edges of the top face fill back into a face.
        int32_t top_edges[16];
        int top = -1;
        for (int i = 1; i <= nf; i++) {
            CadFaceInfo fi;
            if (cad_face_info(box, i, &fi) && fi.centroid[2] > 14.9) top = i;
        }
        int ne = top > 0 ? cad_face_edges(box, top, top_edges, 16) : 0;
        const CadShape *owners[16];
        for (int i = 0; i < ne; i++) owners[i] = box;
        CadShape *patch = ne == 4 ? cad_fill(owners, top_edges, 4) : NULL;
        CHECK(patch && cad_is_surface(patch), "patch %d edges", ne);
        if (patch) {
            cad_properties(patch, &p);
            CHECK(NEAR(p.area, 600, 1), "patch area %f", p.area);
        }
        CadShape *thick = patch ? cad_thicken(patch, 2) : NULL;
        CHECK(thick && cad_solid_count(thick) == 1, "thicken patch");
    }

    // Splines: a lone closed spline through circle points, and a loop that
    // mixes a line with a spline.
    {
        double pool[2 * 130];
        int n = 0;
        for (int i = 0; i <= 64; i++) {
            double a = 2 * M_PI * i / 64;
            pool[2 * n] = 10 * cos(a);
            pool[2 * n + 1] = 10 * sin(a);
            n++;
        }
        CadSegment sp = {.kind = CAD_SPLINE, .start = 0, .sweep = 65};
        int32_t one1 = 1;
        CadShape *sf = cad_face2(&xy, &sp, &one1, 1, pool, n);
        CHECK(sf, "closed spline face: %s", cad_last_error());
        if (sf) {
            cad_properties(sf, &p);
            CHECK(NEAR(p.area, M_PI * 100, 0.2), "closed spline area %f", p.area);
        }
        int base = n;
        for (int i = 0; i <= 32; i++) {
            double a = M_PI * i / 32;
            pool[2 * n] = 10 * cos(a);
            pool[2 * n + 1] = 10 * sin(a);
            n++;
        }
        CadSegment mix[2] = {
            {.kind = CAD_LINE, .a = {-10, 0}, .b = {10, 0}},
            {.kind = CAD_SPLINE, .start = base, .sweep = 33},
        };
        int32_t two = 2;
        CadShape *mf = cad_face2(&xy, mix, &two, 1, pool, n);
        CHECK(mf, "line + spline face: %s", cad_last_error());
        CadShape *dome = mf ? cad_extrude(mf, (double[3]){0, 0, 1}, 5, 0, 0) : NULL;
        if (dome) {
            cad_properties(dome, &p);
            CHECK(NEAR(p.volume, M_PI * 50 * 5, 1), "half disc volume %f", p.volume);
        }
        CadShape *open = cad_wire2(&xy, &mix[1], 1, pool, n);
        CHECK(open && !cad_is_null(open), "open spline path");
    }

    // A fillet on one edge of a smooth loop runs all the way round it.
    {
        CadSegment rr[8] = {
            {.kind = CAD_LINE, .a = {5, 0}, .b = {25, 0}},
            {.kind = CAD_ARC, .center = {25, 5}, .radius = 5, .start = -M_PI / 2, .sweep = M_PI / 2},
            {.kind = CAD_LINE, .a = {30, 5}, .b = {30, 15}},
            {.kind = CAD_ARC, .center = {25, 15}, .radius = 5, .start = 0, .sweep = M_PI / 2},
            {.kind = CAD_LINE, .a = {25, 20}, .b = {5, 20}},
            {.kind = CAD_ARC, .center = {5, 15}, .radius = 5, .start = M_PI / 2, .sweep = M_PI / 2},
            {.kind = CAD_LINE, .a = {0, 15}, .b = {0, 5}},
            {.kind = CAD_ARC, .center = {5, 5}, .radius = 5, .start = M_PI, .sweep = M_PI / 2},
        };
        int32_t eight = 8;
        CadShape *rf = cad_face(&xy, rr, &eight, 1);
        CadShape *slab = rf ? cad_extrude(rf, (double[3]){0, 0, 1}, 6, 0, 0) : NULL;
        CHECK(slab, "rounded slab");
        int top_edge = 0;
        if (slab) {
            int ne = cad_edge_count(slab);
            for (int i = 1; i <= ne; i++) {
                CadEdgeInfo ei;
                if (cad_edge_info(slab, i, &ei) && ei.kind == 0 && NEAR(ei.mid[2], 6, 1e-6) && NEAR(ei.mid[1], 0, 1e-6)) top_edge = i;
            }
        }
        CadShape *soft = top_edge ? cad_fillet(slab, (int32_t[1]){top_edge}, 1, 1, 0) : NULL;
        CHECK(soft, "chain fillet: %s", cad_last_error());
        if (soft) CHECK(cad_face_count(soft) == cad_face_count(slab) + 8, "chain fillet faces %d vs %d", cad_face_count(soft), cad_face_count(slab));
    }

    // Draft: the four side walls of a 20 x 20 x 10 block, 5 degrees, hinged
    // at the bottom, make it narrower at the top.
    {
        CadShape *blk = cad_box((double[3]){-10, -10, 0}, 20, 20, 10);
        int32_t sides[8];
        int ns = 0;
        for (int i = 1; i <= cad_face_count(blk) && ns < 8; i++) {
            CadFaceInfo fi;
            if (cad_face_info(blk, i, &fi) && fabs(fi.normal[2]) < 1e-6) sides[ns++] = i;
        }
        CadShape *dr = ns == 4 ? cad_draft(blk, sides, 4, (double[3]){0, 0, 1}, (double[3]){0, 0, 0}, 5 * M_PI / 180) : NULL;
        CHECK(dr && cad_solid_count(dr) == 1, "draft: %s", cad_last_error());
        if (dr) {
            cad_properties(dr, &p);
            double t = 10 * tan(5 * M_PI / 180), top = 20 - 2 * t;
            double expect = 10.0 / 3 * (400 + top * top + 20 * top);
            CHECK(NEAR(p.volume, expect, 1), "draft volume %f vs %f", p.volume, expect);
        }
    }

    // Threads: an M10 x 1.5 shaft, and the same thread cut into a hole.
    {
        CadShape *rod = cad_cylinder((double[3]){0, 0, 0}, (double[3]){0, 0, 1}, 5, 20);
        int side = 0;
        for (int i = 1; rod && i <= cad_face_count(rod); i++) {
            CadFaceInfo fi;
            if (cad_face_info(rod, i, &fi) && fi.cylindrical) side = i;
        }
        CadShape *bolt = side ? cad_thread(rod, side, 1.5, 0, 15, 0, 0, 0) : NULL;
        CHECK(bolt && cad_solid_count(bolt) == 1, "external thread: %s", cad_last_error());
        if (bolt) {
            CadProperties q;
            cad_properties(bolt, &q);
            double removed = M_PI * 25 * 20 - q.volume;
            CHECK(removed > 100 && removed < 180, "thread removed %f", removed);
            CHECK(NEAR(q.bbox_max[2], 20, 1e-3) && NEAR(q.bbox_min[2], 0, 1e-3), "thread keeps the length");
        }
        CadShape *blockh = cad_box((double[3]){-10, -10, 0}, 20, 20, 12);
        CadShape *bore = cad_cylinder((double[3]){0, 0, -1}, (double[3]){0, 0, 1}, 4.2, 14);
        CadShape *nut = (blockh && bore) ? cad_boolean(blockh, bore, CAD_CUT) : NULL;
        int hole = 0;
        for (int i = 1; nut && i <= cad_face_count(nut); i++) {
            CadFaceInfo fi;
            if (cad_face_info(nut, i, &fi) && fi.cylindrical) hole = i;
        }
        CadShape *tapped = hole ? cad_thread(nut, hole, 1.5, 0, 0, 0, 0, 0) : NULL;
        CHECK(tapped && cad_solid_count(tapped) == 1, "internal thread: %s", cad_last_error());
        if (tapped && nut) {
            CadProperties a, b;
            cad_properties(nut, &a);
            cad_properties(tapped, &b);
            CHECK(b.volume < a.volume - 50, "tapping removes material %f", a.volume - b.volume);
        }
    }

    // Rib: an L bracket (40 long, 40 tall, 5 thick, 20 wide) braced by a
    // 4 mm web drawn on its middle plane from the upright to the base.
    {
        CadShape *base = cad_box((double[3]){0, -10, 0}, 40, 20, 5);
        CadShape *up = cad_box((double[3]){0, -10, 0}, 5, 20, 40);
        CadShape *ell = (base && up) ? cad_boolean(base, up, CAD_FUSE) : NULL;
        CadPlane front = {.origin = {0, 0, 0}, .xdir = {1, 0, 0}, .normal = {0, -1, 0}};
        CadSegment diag = {.kind = CAD_LINE, .a = {5, 30}, .b = {30, 5}};
        CadShape *w = cad_wire(&front, &diag, 1);
        CadShape *ribbed = (ell && w) ? cad_rib(ell, w, &front, 4) : NULL;
        CHECK(ribbed && cad_solid_count(ribbed) == 1, "rib: %s", cad_last_error());
        if (ribbed && ell) {
            CadProperties a, b;
            cad_properties(ell, &a);
            cad_properties(ribbed, &b);
            double web = 0.5 * 25 * 25 * 4;
            CHECK(NEAR(b.volume - a.volume, web, web * 0.05), "rib adds %f vs %f", b.volume - a.volume, web);
        }
    }

    // Coil: 5 turns of 2 mm wire on a 10 mm radius, 5 mm pitch.
    {
        CadShape *spring = cad_coil((double[3]){0, 0, 0}, (double[3]){0, 0, 1}, 10, 5, 25, 1, 0);
        CHECK(spring && cad_solid_count(spring) == 1, "coil: %s", cad_last_error());
        if (spring) {
            CadProperties q;
            cad_properties(spring, &q);
            double len = 5 * hypot(2 * M_PI * 10, 5), expect = M_PI * 1 * len;
            CHECK(NEAR(q.volume, expect, expect * 0.03), "coil volume %f vs %f", q.volume, expect);
        }
        CHECK(!cad_coil((double[3]){0, 0, 0}, (double[3]){0, 0, 1}, 10, 1.5, 25, 1, 0), "touching turns refused");
    }

    // Quick bounds of a box.
    {
        CadShape *bx = cad_box((double[3]){1, 2, 3}, 10, 20, 30);
        double lo[3], hi[3];
        CHECK(bx && cad_bounds(bx, lo, hi) == 1, "bounds: %s", cad_last_error());
        CHECK(NEAR(lo[0], 1, 0.01) && NEAR(hi[2], 33, 0.01), "bounds values %f %f", lo[0], hi[2]);
    }

    // Errors come back as messages, not crashes.
    CadShape *bad = cad_fillet(box, (int32_t[1]){999}, 1, 1, 0);
    CHECK(!bad && cad_last_error()[0], "bad edge id gives an error");
    CadShape *toobig = cad_fillet(box, verticals, 1, 50, 0);
    CHECK(!toobig, "huge fillet fails cleanly");

    // Values a person can type into a feature's fields that make no shape:
    // each must come back as an error message, never a crash or an empty solid.
    {
        double o[3] = {0, 0, 0}, z[3] = {0, 0, 1};
        double nan = 0.0 / 0.0;
        CHECK(!cad_box(o, 0, 10, 10), "zero-width box refused");
        CadShape *flipped = cad_box((double[3]){5, 0, 0}, -5, 10, 10);
        CadProperties fp;
        CHECK(flipped && cad_properties(flipped, &fp) == 1 && NEAR(fp.volume, 500, 0.01), "a box dragged the other way is the same box");
        cad_free(flipped);
        CHECK(!cad_box(o, nan, 10, 10), "box with a NaN size refused");
        CHECK(!cad_cylinder(o, z, 0, 10), "zero-radius cylinder refused");
        CHECK(!cad_cylinder(o, (double[3]){0, 0, 0}, 5, 10), "cylinder with no direction refused");
        CHECK(!cad_sphere(o, -1), "negative sphere refused");
        CadShape *face = rect_with_hole();
        CHECK(face != NULL, "profile for extrude checks");
        CHECK(!cad_extrude(face, z, 0, 0, 0), "extrude of zero depth refused");
        CHECK(!cad_extrude(face, z, nan, 0, 0), "extrude of NaN depth refused");
        CHECK(!cad_extrude(face, (double[3]){0, 0, 0}, 10, 0, 0), "extrude with no direction refused");
        CadShape *cube = cad_box(o, 10, 10, 10);
        CHECK(!cad_scale(cube, o, 0), "scaling to nothing refused");
        CHECK(!cad_scale(cube, o, nan), "scaling by NaN refused");
        CHECK(!cad_shell(cube, (int32_t[1]){1}, 1, 20), "shell thicker than the part refused");
        CHECK(!cad_thicken(face, 0), "thickening by zero refused");
        CadShape *cyl = cad_cylinder(o, z, 5, 20);
        CHECK(!cad_thread(cyl, 1, 0, 0, 0, 0, 0, 0), "thread with zero pitch refused");
        CHECK(!cad_thread(cyl, 1, -1, 0, 0, 0, 0, 0), "thread with negative pitch refused");
        CHECK(!cad_hole(cube, (double[3]){5, 5, 10}, (double[3]){0, 0, -1}, 0, 5, 0, 0, 0, 0, 0), "zero-diameter hole refused");
        CHECK(!cad_chamfer(cube, (int32_t[1]){1}, 1, 0, 0), "zero chamfer refused");
        CHECK(!cad_fillet(cube, (int32_t[1]){1}, 1, 0, 0), "zero fillet refused");
        CHECK(!cad_fillet(cube, (int32_t[1]){1}, 1, nan, 0), "NaN fillet refused");
        CHECK(!cad_revolve(face, o, z, 0), "revolve by zero degrees refused");
        cad_free(face);
        cad_free(cube);
        cad_free(cyl);
    }

    printf("%s (%d failures)\n", failures ? "FAILED" : "ok", failures);
    return failures ? 1 : 0;
}

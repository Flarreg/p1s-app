// C interface to the OpenCascade modelling kernel, for the CAD tab.
//
// Swift sees only these plain C types through the bridging header. Shapes
// are opaque handles that the caller frees with cad_free. Every function
// that can fail returns NULL (or 0) and leaves a message for cad_last_error.
// All lengths are millimetres, angles radians.
#ifndef CAD_KERNEL_H
#define CAD_KERNEL_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct CadShape CadShape;

/// A sketch plane: origin, X direction and normal (Y = normal × X).
typedef struct {
    double origin[3];
    double xdir[3];
    double normal[3];
} CadPlane;

enum { CAD_LINE = 0, CAD_ARC = 1, CAD_CIRCLE = 2, CAD_SPLINE = 3 };

/// A 2D boundary piece on a sketch plane (same meaning as p1s-cad's Segment).
typedef struct {
    int32_t kind;
    double a[2], b[2];   // line ends
    double center[2];    // arc and circle
    double radius;
    double start, sweep; // arc: start angle, signed sweep. spline: first point index in the pool, point count
} CadSegment;

enum { CAD_FUSE = 0, CAD_CUT = 1, CAD_COMMON = 2 };

/// Shape and error handling.
const char *cad_last_error(void);
void cad_free(CadShape *s);
CadShape *cad_copy(const CadShape *s);
int32_t cad_is_null(const CadShape *s);
/// 0 empty, 1 solid(s), 2 shell/face only, 3 wire/edges, 4 other.
int32_t cad_kind(const CadShape *s);
int32_t cad_solid_count(const CadShape *s);
/// Repairs small gaps and wrong orientations. Returns a new shape.
CadShape *cad_fix(const CadShape *s);

/// Faces and wires from sketch loops. `loop_sizes[0]` segments make the
/// outer loop, each further entry a hole.
CadShape *cad_face(const CadPlane *plane, const CadSegment *segs, const int32_t *loop_sizes, int32_t loop_count);
CadShape *cad_wire(const CadPlane *plane, const CadSegment *segs, int32_t count);
/// Same as cad_face / cad_wire, with a pool of 2D points (x, y pairs) that
/// CAD_SPLINE segments index. A spline segment becomes one smooth B-spline
/// edge through its points.
CadShape *cad_face2(const CadPlane *plane, const CadSegment *segs, const int32_t *loop_sizes, int32_t loop_count, const double *pool, int32_t pool_count);
CadShape *cad_wire2(const CadPlane *plane, const CadSegment *segs, int32_t count, const double *pool, int32_t pool_count);
CadShape *cad_polyline_wire(const double *points3, int32_t count, int32_t closed);

/// Solids from profiles.
/// Extrude along `dir` by `forward`, and by `backward` the other way.
/// `taper` (radians) leans the side faces in (positive) or out.
CadShape *cad_extrude(const CadShape *profile, const double dir[3], double forward, double backward, double taper);
CadShape *cad_revolve(const CadShape *profile, const double axis_origin[3], const double axis_dir[3], double angle);
CadShape *cad_sweep(const CadShape *profile, const CadShape *path, int32_t frenet);
CadShape *cad_loft(const CadShape *const *profiles, int32_t count, int32_t solid, int32_t ruled);

/// Primitives.
CadShape *cad_box(const double origin[3], double dx, double dy, double dz);
CadShape *cad_cylinder(const double origin[3], const double dir[3], double radius, double height);
CadShape *cad_sphere(const double center[3], double radius);
CadShape *cad_cone(const double origin[3], const double dir[3], double r1, double r2, double height);
CadShape *cad_torus(const double origin[3], const double dir[3], double r1, double r2);

/// Booleans and modifiers. Edge and face ids are 1-based indices into the
/// shape's edge or face map (see cad_edge_info / cad_face_info).
CadShape *cad_boolean(const CadShape *a, const CadShape *b, int32_t op);
CadShape *cad_compound(const CadShape *const *shapes, int32_t count);
/// `r2` > 0 makes a variable fillet from `r1` at the edge's start to `r2`.
CadShape *cad_fillet(const CadShape *s, const int32_t *edges, int32_t count, double r1, double r2);
/// `d2` > 0 makes an asymmetric chamfer (d1 on the first face).
CadShape *cad_chamfer(const CadShape *s, const int32_t *edges, int32_t count, double d1, double d2);
/// Hollow out, removing the given faces. Positive thickness grows inward.
CadShape *cad_shell(const CadShape *s, const int32_t *faces, int32_t count, double thickness);
/// A web of `thickness` (centred on the sketch plane) that fills between an
/// open sketch curve and the body, fused to it.
/// A coil spring: a round wire of `wire_radius` along a helix of `radius`
/// and `pitch`, `height` tall, standing on `origin` along `axis`.
CadShape *cad_coil(const double origin[3], const double axis[3], double radius, double pitch, double height, double wire_radius, int32_t left_hand);
CadShape *cad_rib(const CadShape *body, const CadShape *wire, const CadPlane *plane, double thickness);
/// Cuts a modelled 60 degree thread into a cylindrical face: outward on a
/// shaft, into the wall on a hole. `depth` 0 picks the ISO depth for the
/// pitch; `length` 0 threads the whole face; `offset` skips from the face's
/// start (its lower end along the cylinder axis, or the upper end with `from_end`).
CadShape *cad_thread(const CadShape *s, int32_t face, double pitch, double depth, double length, double offset, int32_t left_hand, int32_t from_end);
/// Tilts faces by `angle` (radians) away from the pull direction, hinged
/// where they cross the neutral plane through `neutral` normal to `pull`.
CadShape *cad_draft(const CadShape *s, const int32_t *faces, int32_t count, const double pull[3], const double neutral[3], double angle);
/// Moves a whole face along its normal (push/pull on planar faces).
CadShape *cad_offset_face(const CadShape *s, int32_t face, double distance);
/// A drilled hole into `s` at `point`, going along `dir` (into the part).
/// depth <= 0 is through all. cb_* is a counterbore, cs_* a countersink
/// (cs_angle is the full included angle). tip_angle > 0 adds a drill point.
CadShape *cad_hole(const CadShape *s, const double point[3], const double dir[3], double diameter, double depth,
                   double cb_diameter, double cb_depth, double cs_diameter, double cs_angle, double tip_angle);
/// The solid that cad_hole removes, for patterns. `through_length` is used
/// when depth <= 0.
CadShape *cad_hole_tool(const double point[3], const double dir[3], double diameter, double depth, double through_length,
                        double cb_diameter, double cb_depth, double cs_diameter, double cs_angle, double tip_angle);
/// Affine transform: 3×4 row-major matrix (rotation/scale | translation).
CadShape *cad_transform(const CadShape *s, const double m[12]);
CadShape *cad_mirror(const CadShape *s, const double point[3], const double normal[3]);
/// Scales about `center`.
CadShape *cad_scale(const CadShape *s, const double center[3], double factor);
/// Keeps what lies on the side of the plane opposite its normal.
CadShape *cad_section_cut(const CadShape *s, const double point[3], const double normal[3]);
/// The intersection curves of `s` with a plane.
CadShape *cad_section_curves(const CadShape *s, const double point[3], const double normal[3]);
/// Splits a solid with a plane: both halves in a compound.
CadShape *cad_split(const CadShape *s, const double point[3], const double normal[3]);
/// Thickens a face or shell into a solid.
CadShape *cad_thicken(const CadShape *s, double thickness);
/* Sews faces and shells within `tolerance` into one shell; with make_solid,
 * a closed result becomes a solid. */
CadShape *cad_sew(const CadShape *const *shapes, int32_t count, double tolerance, int32_t make_solid);
/* A surface filling a closed boundary; edge i is edge number edges[i] of
 * shapes[i]. */
CadShape *cad_fill(const CadShape *const *shapes, const int32_t *edges, int32_t count);
/* Whether a shape holds only faces and shells, no solid. */
int32_t cad_is_surface(const CadShape *s);

/// Topology for picking and references.
int32_t cad_face_count(const CadShape *s);
int32_t cad_edge_count(const CadShape *s);
int32_t cad_vertex_count(const CadShape *s);
typedef struct {
    double centroid[3];
    double normal[3];  // at the centroid, outward
    double area;
    int32_t planar;    // 1 when flat: then origin/xdir/normal make a sketch plane
    int32_t cylindrical;
    double axis_origin[3], axis_dir[3], radius; // for cylinders and cones
    CadPlane plane;
} CadFaceInfo;
typedef struct {
    double start[3], end[3], mid[3];
    double tangent[3]; // at mid
    double length;
    int32_t kind;      // 0 line, 1 circle/arc, 2 other
    double center[3], axis[3], radius;
    int32_t closed;
    int32_t seam;      // where a closed surface meets itself: not drawn or offered
} CadEdgeInfo;
int32_t cad_face_info(const CadShape *s, int32_t face, CadFaceInfo *out);
int32_t cad_edge_info(const CadShape *s, int32_t edge, CadEdgeInfo *out);
int32_t cad_vertex_point(const CadShape *s, int32_t vertex, double out[3]);
/// Edge ids (1-based) bounding a face, written to `out` (up to `cap`).
int32_t cad_face_edges(const CadShape *s, int32_t face, int32_t *out, int32_t cap);
CadShape *cad_sub_face(const CadShape *s, int32_t face);
CadShape *cad_sub_edge(const CadShape *s, int32_t edge);
CadShape *cad_point(const double p[3]);

/// Triangles for drawing. Every triangle knows its face id and every edge
/// polyline its edge id, so a tap maps back to topology.
typedef struct {
    int32_t vertex_count, triangle_count;
    float *positions;           // 3 per vertex
    float *normals;             // 3 per vertex
    uint32_t *indices;          // 3 per triangle
    int32_t *triangle_face;     // 1-based face id per triangle
    int32_t edge_count;         // number of edges
    int32_t edge_point_count;
    float *edge_points;         // 3 per point
    int32_t *edge_starts;       // edge_count + 1 offsets into edge_points
} CadMesh;
CadMesh *cad_mesh(const CadShape *s, double linear_deflection, double angular_deflection);
void cad_mesh_free(CadMesh *m);

/// Hidden-line projection for drawings. `dir` is the way the eye looks
/// (towards the model) and `up` points up on the sheet. Polylines come back in
/// sheet millimetres: x to the right, y up. Visible lines first (sharp edges,
/// tangent edges and silhouettes), then hidden ones.
typedef struct {
    int32_t visible_count;
    int32_t hidden_count;
    int32_t point_count;
    double *points;   // 2 per point
    int32_t *starts;  // visible_count + hidden_count + 1 offsets into points
    int32_t *kinds;   // per polyline: 0 sharp, 1 tangent, 2 silhouette
} CadDrawing;
CadDrawing *cad_hlr(const CadShape *s, const double dir[3], const double up[3], double deflection, int32_t with_hidden);
void cad_drawing_free(CadDrawing *d);

/// Measurement.
typedef struct {
    double volume, area;
    double center[3];
    double bbox_min[3], bbox_max[3];
} CadProperties;
int32_t cad_properties(const CadShape *s, CadProperties *out);
/// The shape's bounding box, quickly (no mass properties). 0 if empty.
int32_t cad_bounds(const CadShape *s, double lo[3], double hi[3]);
/// Minimum distance between two shapes, with the closest points.
double cad_distance(const CadShape *a, const CadShape *b, double p1[3], double p2[3]);

/// Files.
int32_t cad_write_step(const CadShape *const *shapes, const char *const *names, int32_t count, const char *path);
CadShape *cad_read_step(const char *path);
int32_t cad_write_stl(const CadShape *s, const char *path, double deflection);
CadShape *cad_read_brep(const char *path);
int32_t cad_write_brep(const CadShape *s, const char *path);

#ifdef __cplusplus
}
#endif
#endif

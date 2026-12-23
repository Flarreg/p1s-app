// OpenCascade behind a small C interface for the CAD tab. Builds against
// OCCT 7.6 (Linux tests) and 7.9 (iOS).
#include "cad_kernel.h"

#include <BRepAdaptor_Curve.hxx>
#include <BRepAdaptor_Surface.hxx>
#include <BRepAlgoAPI_Common.hxx>
#include <BRepAlgoAPI_Cut.hxx>
#include <BRepAlgoAPI_Fuse.hxx>
#include <BRepAlgoAPI_Section.hxx>
#include <BRepAlgoAPI_Splitter.hxx>
#include <BRepBndLib.hxx>
#include <BRepBuilderAPI_GTransform.hxx>
#include <BRepBuilderAPI_MakeEdge.hxx>
#include <BRepBuilderAPI_MakeFace.hxx>
#include <BRepBuilderAPI_MakePolygon.hxx>
#include <BRepBuilderAPI_MakeVertex.hxx>
#include <BRepBuilderAPI_MakeWire.hxx>
#include <BRepBuilderAPI_MakeSolid.hxx>
#include <BRepBuilderAPI_Sewing.hxx>
#include <BRepOffsetAPI_MakeFilling.hxx>
#include <BRepOffsetAPI_DraftAngle.hxx>
#include <BRepLib.hxx>
#include <BRepFeat_MakeLinearForm.hxx>
#include <Geom_Plane.hxx>
#include <Geom2d_Line.hxx>
#include <Geom_CylindricalSurface.hxx>
#include <gp_Cylinder.hxx>
#include <gp_Lin2d.hxx>
#include <ShapeFix_Solid.hxx>
#include <BRepCheck_Analyzer.hxx>
#include <BRepBuilderAPI_Transform.hxx>
#include <BRepExtrema_DistShapeShape.hxx>
#include <BRepFilletAPI_MakeChamfer.hxx>
#include <BRepFilletAPI_MakeFillet.hxx>
#include <BRepGProp.hxx>
#include <BRepLProp_SLProps.hxx>
#include <BRepMesh_IncrementalMesh.hxx>
#include <BRepOffsetAPI_MakePipe.hxx>
#include <BRepOffsetAPI_MakePipeShell.hxx>
#include <BRepOffsetAPI_MakeThickSolid.hxx>
#include <BRepOffsetAPI_ThruSections.hxx>
#include <BRepPrimAPI_MakeBox.hxx>
#include <BRepPrimAPI_MakeCone.hxx>
#include <BRepPrimAPI_MakeCylinder.hxx>
#include <BRepPrimAPI_MakeHalfSpace.hxx>
#include <BRepPrimAPI_MakePrism.hxx>
#include <BRepPrimAPI_MakeRevol.hxx>
#include <BRepPrimAPI_MakeSphere.hxx>
#include <BRepPrimAPI_MakeTorus.hxx>
#include <BRepTools.hxx>
#include <BRep_Builder.hxx>
#include <BRep_Tool.hxx>
#include <Bnd_Box.hxx>
#include <GCPnts_AbscissaPoint.hxx>
#include <GCPnts_TangentialDeflection.hxx>
#include <GProp_GProps.hxx>
#include <HLRAlgo_Projector.hxx>
#include <HLRBRep_Algo.hxx>
#include <HLRBRep_HLRToShape.hxx>
#include <GeomAPI_ProjectPointOnSurf.hxx>
#include <GeomAPI_Interpolate.hxx>
#include <Geom_BSplineCurve.hxx>
#include <TColgp_HArray1OfPnt.hxx>
#include <Interface_Static.hxx>
#include <LocOpe_DPrism.hxx>
#include <Message.hxx>
#include <Message_Messenger.hxx>
#include <Message_PrinterOStream.hxx>
#include <Poly_Triangulation.hxx>
#include <STEPControl_Reader.hxx>
#include <STEPControl_Writer.hxx>
#include <ShapeFix_Shape.hxx>
#include <ShapeFix_Wire.hxx>
#include <Standard_Failure.hxx>
#include <StlAPI_Writer.hxx>
#include <TopExp.hxx>
#include <TopExp_Explorer.hxx>
#include <TopTools_IndexedDataMapOfShapeListOfShape.hxx>
#include <TopTools_IndexedMapOfShape.hxx>
#include <TopTools_ListOfShape.hxx>
#include <TopoDS.hxx>
#include <TopoDS_Compound.hxx>
#include <TopoDS_Edge.hxx>
#include <TopoDS_Face.hxx>
#include <TopoDS_Shape.hxx>
#include <TopoDS_Vertex.hxx>
#include <TopoDS_Wire.hxx>
#include <gp_Ax2.hxx>
#include <gp_Ax3.hxx>
#include <gp_Circ.hxx>
#include <gp_GTrsf.hxx>
#include <gp_Pln.hxx>
#include <gp_Trsf.hxx>

#include <cmath>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

struct CadShape {
    TopoDS_Shape shape;
};

namespace {

thread_local std::string g_error;

void set_error(const std::string &msg) { g_error = msg; }

void quiet();

CadShape *wrap(const TopoDS_Shape &s) {
    if (s.IsNull()) {
        if (g_error.empty()) set_error("The operation made nothing");
        return nullptr;
    }
    return new CadShape{s};
}

template <typename F>
CadShape *guard(const char *what, F &&f) {
    g_error.clear();
    quiet();
    try {
        return f();
    } catch (const Standard_Failure &e) {
        const char *m = e.GetMessageString();
        set_error(std::string(what) + " failed" + (m && *m ? std::string(": ") + m : std::string()));
    } catch (const std::exception &e) {
        set_error(std::string(what) + " failed: " + e.what());
    } catch (...) {
        set_error(std::string(what) + " failed");
    }
    return nullptr;
}

template <typename F>
int32_t guard_int(const char *what, F &&f) {
    g_error.clear();
    quiet();
    try {
        return f();
    } catch (const Standard_Failure &e) {
        const char *m = e.GetMessageString();
        set_error(std::string(what) + " failed" + (m && *m ? std::string(": ") + m : std::string()));
    } catch (...) {
        set_error(std::string(what) + " failed");
    }
    return 0;
}

gp_Pnt pnt(const double p[3]) { return gp_Pnt(p[0], p[1], p[2]); }

bool dir_ok(const double d[3]) { return std::isfinite(d[0]) && std::isfinite(d[1]) && std::isfinite(d[2]) && (d[0] * d[0] + d[1] * d[1] + d[2] * d[2]) > 1e-24; }

/// A size typed into a field: a finite number above `min`. NaN and
/// infinity would otherwise build a shape of garbage coordinates.
static void need_size(double v, const char *what, double min = 1e-6) {
    if (!std::isfinite(v) || v < min) throw Standard_Failure(what);
}

static void need_finite(double v, const char *what) {
    if (!std::isfinite(v)) throw Standard_Failure(what);
}


gp_Dir dir(const double d[3]) { return gp_Dir(d[0], d[1], d[2]); }

gp_Ax3 axes(const CadPlane &p) { return gp_Ax3(pnt(p.origin), dir(p.normal), dir(p.xdir)); }

gp_Pnt on_plane(const gp_Ax3 &ax, double u, double v) {
    const gp_Pnt &o = ax.Location();
    const gp_Dir &x = ax.XDirection();
    const gp_Dir &y = ax.YDirection();
    return gp_Pnt(o.X() + u * x.X() + v * y.X(), o.Y() + u * x.Y() + v * y.Y(), o.Z() + u * x.Z() + v * y.Z());
}

void out3(double o[3], const gp_XYZ &v) {
    o[0] = v.X();
    o[1] = v.Y();
    o[2] = v.Z();
}

/// The 2D point pool that CAD_SPLINE segments index.
struct Pool {
    const double *xy = nullptr;
    int32_t count = 0;
    void at(int32_t i, double &u, double &v) const {
        if (!xy || i < 0 || i >= count) throw Standard_Failure("spline point out of range");
        u = xy[2 * i];
        v = xy[2 * i + 1];
    }
    int32_t first(const CadSegment &s) const { return (int32_t)std::lround(s.start); }
    int32_t size(const CadSegment &s) const { return (int32_t)std::lround(s.sweep); }
};

void seg_start(const CadSegment &s, const Pool &pool, double &u, double &v) {
    if (s.kind == CAD_LINE) {
        u = s.a[0];
        v = s.a[1];
    } else if (s.kind == CAD_SPLINE) {
        pool.at(pool.first(s), u, v);
    } else {
        u = s.center[0] + s.radius * std::cos(s.start);
        v = s.center[1] + s.radius * std::sin(s.start);
    }
}

void seg_end(const CadSegment &s, const Pool &pool, double &u, double &v) {
    if (s.kind == CAD_LINE) {
        u = s.b[0];
        v = s.b[1];
    } else if (s.kind == CAD_SPLINE) {
        pool.at(pool.first(s) + pool.size(s) - 1, u, v);
    } else {
        u = s.center[0] + s.radius * std::cos(s.start + s.sweep);
        v = s.center[1] + s.radius * std::sin(s.start + s.sweep);
    }
}

/// A smooth curve through a spline segment's points. A run that ends where it
/// starts becomes a periodic curve, so a lone closed spline has no corner.
Handle(Geom_BSplineCurve) spline_curve(const gp_Ax3 &ax, const CadSegment &s, const Pool &pool, bool &periodic) {
    std::vector<gp_Pnt> pts;
    int32_t first = pool.first(s), n = pool.size(s);
    for (int32_t i = 0; i < n; i++) {
        double u, v;
        pool.at(first + i, u, v);
        gp_Pnt p = on_plane(ax, u, v);
        if (!pts.empty() && pts.back().Distance(p) < 1e-6) continue;
        pts.push_back(p);
    }
    periodic = pts.size() > 3 && pts.front().Distance(pts.back()) < 1e-6;
    if (periodic) pts.pop_back();
    if (pts.size() < 2) throw Standard_Failure("a spline needs two points");
    Handle(TColgp_HArray1OfPnt) arr = new TColgp_HArray1OfPnt(1, (int)pts.size());
    for (size_t i = 0; i < pts.size(); i++) arr->SetValue((int)i + 1, pts[i]);
    GeomAPI_Interpolate interp(arr, periodic ? Standard_True : Standard_False, 1e-7);
    interp.Perform();
    if (!interp.IsDone()) throw Standard_Failure("spline");
    return interp.Curve();
}

/// Builds one closed or open wire from segments with shared vertices.
TopoDS_Wire make_wire(const gp_Ax3 &ax, const CadSegment *segs, int32_t n, bool closed, const Pool &pool = Pool()) {
    BRepBuilderAPI_MakeWire mw;
    if (n == 1 && segs[0].kind == CAD_CIRCLE) {
        gp_Circ c(gp_Ax2(on_plane(ax, segs[0].center[0], segs[0].center[1]), ax.Direction(), ax.XDirection()), segs[0].radius);
        mw.Add(BRepBuilderAPI_MakeEdge(c).Edge());
        return mw.Wire();
    }
    if (n == 1 && segs[0].kind == CAD_SPLINE) {
        bool periodic = false;
        Handle(Geom_BSplineCurve) c = spline_curve(ax, segs[0], pool, periodic);
        if (periodic || !closed) {
            mw.Add(BRepBuilderAPI_MakeEdge(c).Edge());
            if (!mw.IsDone()) throw Standard_Failure("spline");
            return mw.Wire();
        }
    }
    double u, v;
    seg_start(segs[0], pool, u, v);
    TopoDS_Vertex first = BRepBuilderAPI_MakeVertex(on_plane(ax, u, v));
    TopoDS_Vertex prev = first;
    for (int32_t i = 0; i < n; i++) {
        const CadSegment &s = segs[i];
        TopoDS_Vertex next;
        if (closed && i == n - 1) {
            next = first;
        } else {
            seg_end(s, pool, u, v);
            next = BRepBuilderAPI_MakeVertex(on_plane(ax, u, v));
        }
        if (s.kind == CAD_LINE) {
            mw.Add(BRepBuilderAPI_MakeEdge(prev, next).Edge());
        } else if (s.kind == CAD_ARC) {
            gp_Dir axis = s.sweep >= 0 ? ax.Direction() : ax.Direction().Reversed();
            gp_Circ c(gp_Ax2(on_plane(ax, s.center[0], s.center[1]), axis, ax.XDirection()), s.radius);
            mw.Add(BRepBuilderAPI_MakeEdge(c, prev, next).Edge());
        } else if (s.kind == CAD_SPLINE) {
            bool periodic = false;
            Handle(Geom_BSplineCurve) c = spline_curve(ax, s, pool, periodic);
            if (periodic) throw Standard_Failure("a closed spline must be its own loop");
            mw.Add(BRepBuilderAPI_MakeEdge(c, prev, next).Edge());
        } else {
            throw Standard_Failure("a full circle must be its own loop");
        }
        prev = next;
    }
    if (!mw.IsDone()) throw Standard_Failure("the loop doesn't join up");
    return mw.Wire();
}

TopoDS_Face face_of(const TopoDS_Shape &s) {
    if (s.ShapeType() == TopAbs_FACE) return TopoDS::Face(s);
    TopExp_Explorer ex(s, TopAbs_FACE);
    if (ex.More()) return TopoDS::Face(ex.Current());
    return TopoDS_Face();
}

TopoDS_Wire wire_of(const TopoDS_Shape &s) {
    if (s.ShapeType() == TopAbs_WIRE) return TopoDS::Wire(s);
    if (s.ShapeType() == TopAbs_FACE) return BRepTools::OuterWire(TopoDS::Face(s));
    if (s.ShapeType() == TopAbs_EDGE) return BRepBuilderAPI_MakeWire(TopoDS::Edge(s)).Wire();
    TopExp_Explorer ex(s, TopAbs_WIRE);
    if (ex.More()) return TopoDS::Wire(ex.Current());
    return TopoDS_Wire();
}

double diagonal(const TopoDS_Shape &s) {
    Bnd_Box b;
    BRepBndLib::Add(s, b);
    if (b.IsVoid()) return 100;
    return std::sqrt(b.SquareExtent());
}

TopoDS_Shape boolean(const TopoDS_Shape &a, const TopoDS_Shape &b, int op) {
    TopoDS_Shape r;
    if (op == CAD_FUSE) {
        BRepAlgoAPI_Fuse f(a, b);
        if (!f.IsDone()) throw Standard_Failure("join");
        f.SimplifyResult();
        r = f.Shape();
    } else if (op == CAD_CUT) {
        BRepAlgoAPI_Cut c(a, b);
        if (!c.IsDone()) throw Standard_Failure("cut");
        c.SimplifyResult();
        r = c.Shape();
    } else {
        BRepAlgoAPI_Common c(a, b);
        if (!c.IsDone()) throw Standard_Failure("intersect");
        c.SimplifyResult();
        r = c.Shape();
    }
    return r;
}

TopoDS_Face big_plane(const gp_Pnt &p, const gp_Dir &n, double size) {
    return BRepBuilderAPI_MakeFace(gp_Pln(p, n), -size, size, -size, size).Face();
}

void face_normal(const TopoDS_Face &f, const gp_Pnt &near, gp_Pnt &at, gp_Dir &normal) {
    BRepAdaptor_Surface surf(f);
    Handle(Geom_Surface) gs = BRep_Tool::Surface(f);
    GeomAPI_ProjectPointOnSurf proj(near, gs);
    double u, v;
    if (proj.NbPoints() > 0) {
        proj.LowerDistanceParameters(u, v);
    } else {
        double u0, u1, v0, v1;
        BRepTools::UVBounds(f, u0, u1, v0, v1);
        u = (u0 + u1) / 2;
        v = (v0 + v1) / 2;
    }
    BRepLProp_SLProps props(surf, u, v, 1, 1e-7);
    at = props.Value();
    if (props.IsNormalDefined()) {
        normal = props.Normal();
        if (f.Orientation() == TopAbs_REVERSED) normal.Reverse();
    } else {
        normal = gp_Dir(0, 0, 1);
    }
}

/// A seam is where a closed surface (cylinder, sphere) meets itself. Desktop
/// CADs neither draw nor offer it.
bool is_seam(const TopoDS_Shape &shape, const TopoDS_Edge &e) {
    TopTools_IndexedDataMapOfShapeListOfShape faces;
    TopExp::MapShapesAndAncestors(shape, TopAbs_EDGE, TopAbs_FACE, faces);
    if (!faces.Contains(e)) return false;
    for (TopTools_ListIteratorOfListOfShape it(faces.FindFromKey(e)); it.More(); it.Next())
        if (BRep_Tool::IsClosed(e, TopoDS::Face(it.Value()))) return true;
    return false;
}

void quiet() {
    static bool done = false;
    if (done) return;
    done = true;
    Message::DefaultMessenger()->RemovePrinters(STANDARD_TYPE(Message_PrinterOStream));
}

}  // namespace

extern "C" {

const char *cad_last_error(void) { return g_error.c_str(); }

void cad_free(CadShape *s) { delete s; }

CadShape *cad_copy(const CadShape *s) { return s ? new CadShape{s->shape} : nullptr; }

int32_t cad_is_null(const CadShape *s) { return !s || s->shape.IsNull(); }

int32_t cad_solid_count(const CadShape *s) {
    if (!s || s->shape.IsNull()) return 0;
    int32_t n = 0;
    for (TopExp_Explorer ex(s->shape, TopAbs_SOLID); ex.More(); ex.Next()) n++;
    return n;
}

int32_t cad_kind(const CadShape *s) {
    if (!s || s->shape.IsNull()) return 0;
    if (TopExp_Explorer(s->shape, TopAbs_SOLID).More()) return 1;
    if (TopExp_Explorer(s->shape, TopAbs_FACE).More()) return 2;
    if (TopExp_Explorer(s->shape, TopAbs_EDGE).More()) return 3;
    return 4;
}

CadShape *cad_fix(const CadShape *s) {
    return guard("Repair", [&]() -> CadShape * {
        Handle(ShapeFix_Shape) fix = new ShapeFix_Shape(s->shape);
        fix->Perform();
        return wrap(fix->Shape());
    });
}

CadShape *cad_face2(const CadPlane *plane, const CadSegment *segs, const int32_t *loop_sizes, int32_t loop_count, const double *points, int32_t point_count) {
    return guard("Profile", [&]() -> CadShape * {
        if (loop_count < 1) throw Standard_Failure("no loops");
        Pool pool{points, point_count};
        gp_Ax3 ax = axes(*plane);
        int32_t at = 0;
        TopoDS_Wire outer = make_wire(ax, segs, loop_sizes[0], true, pool);
        at += loop_sizes[0];
        BRepBuilderAPI_MakeFace mf(gp_Pln(ax), outer, Standard_True);
        if (!mf.IsDone()) throw Standard_Failure("outer loop");
        for (int32_t i = 1; i < loop_count; i++) {
            TopoDS_Wire hole = make_wire(ax, segs + at, loop_sizes[i], true, pool);
            at += loop_sizes[i];
            mf.Add(hole);
        }
        Handle(ShapeFix_Shape) fix = new ShapeFix_Shape(mf.Face());
        fix->Perform();
        return wrap(fix->Shape());
    });
}

CadShape *cad_face(const CadPlane *plane, const CadSegment *segs, const int32_t *loop_sizes, int32_t loop_count) {
    return cad_face2(plane, segs, loop_sizes, loop_count, nullptr, 0);
}

CadShape *cad_wire2(const CadPlane *plane, const CadSegment *segs, int32_t count, const double *points, int32_t point_count) {
    return guard("Path", [&]() -> CadShape * {
        if (count < 1) throw Standard_Failure("no curves");
        Pool pool{points, point_count};
        gp_Ax3 ax = axes(*plane);
        // Closed if it ends where it starts.
        double su, sv, eu, ev;
        seg_start(segs[0], pool, su, sv);
        seg_end(segs[count - 1], pool, eu, ev);
        bool closed = count > 1 && std::hypot(su - eu, sv - ev) < 1e-6;
        return wrap(make_wire(ax, segs, count, closed, pool));
    });
}

CadShape *cad_wire(const CadPlane *plane, const CadSegment *segs, int32_t count) {
    return cad_wire2(plane, segs, count, nullptr, 0);
}

CadShape *cad_polyline_wire(const double *points3, int32_t count, int32_t closed) {
    return guard("Polyline", [&]() -> CadShape * {
        BRepBuilderAPI_MakePolygon poly;
        for (int32_t i = 0; i < count; i++) poly.Add(pnt(points3 + 3 * i));
        if (closed) poly.Close();
        return wrap(poly.Wire());
    });
}

CadShape *cad_extrude(const CadShape *profile, const double d[3], double forward, double backward, double taper) {
    return guard("Extrude", [&]() -> CadShape * {
        if (!dir_ok(d)) throw Standard_Failure("no direction");
        need_finite(forward, "the distance isn't a number");
        need_finite(backward, "the distance isn't a number");
        need_finite(taper, "the taper angle isn't a number");
        gp_Dir n = dir(d);
        double total = forward + backward;
        if (std::fabs(total) < 1e-7) throw Standard_Failure("zero distance");
        TopoDS_Shape base = profile->shape;
        if (std::fabs(backward) > 1e-9) {
            gp_Trsf t;
            t.SetTranslation(gp_Vec(n) * -backward);
            base = BRepBuilderAPI_Transform(base, t, true).Shape();
        }
        if (std::fabs(taper) > 1e-9) {
            TopoDS_Face f = face_of(base);
            if (f.IsNull()) throw Standard_Failure("taper needs a face");
            // LocOpe_DPrism extrudes along the face normal.
            gp_Pnt at;
            gp_Dir fn;
            GProp_GProps g;
            BRepGProp::SurfaceProperties(f, g);
            face_normal(f, g.CentreOfMass(), at, fn);
            double h = fn.Dot(n) >= 0 ? total : -total;
            LocOpe_DPrism dp(f, h, taper);
            if (!dp.IsDone()) throw Standard_Failure("taper");
            return wrap(dp.Shape());
        }
        BRepPrimAPI_MakePrism prism(base, gp_Vec(n) * total);
        if (!prism.IsDone()) throw Standard_Failure("prism");
        return wrap(prism.Shape());
    });
}

CadShape *cad_revolve(const CadShape *profile, const double o[3], const double d[3], double angle) {
    return guard("Revolve", [&]() -> CadShape * {
        if (!dir_ok(d)) throw Standard_Failure("no axis");
        need_finite(angle, "the angle isn't a number");
        if (std::fabs(angle) < 1e-9) throw Standard_Failure("a revolve needs an angle above zero");
        gp_Ax1 axis(pnt(o), dir(d));
        if (std::fabs(angle) >= 2 * M_PI - 1e-9) {
            BRepPrimAPI_MakeRevol r(profile->shape, axis);
            return wrap(r.Shape());
        }
        BRepPrimAPI_MakeRevol r(profile->shape, axis, angle);
        return wrap(r.Shape());
    });
}

CadShape *cad_sweep(const CadShape *profile, const CadShape *path, int32_t frenet) {
    return guard("Sweep", [&]() -> CadShape * {
        TopoDS_Wire spine = wire_of(path->shape);
        if (spine.IsNull()) throw Standard_Failure("no path");
        if (!frenet) {
            BRepOffsetAPI_MakePipe pipe(spine, profile->shape);
            pipe.Build();
            if (!pipe.IsDone()) throw Standard_Failure("pipe");
            return wrap(pipe.Shape());
        }
        BRepOffsetAPI_MakePipeShell shell(spine);
        shell.SetMode(Standard_True);
        shell.Add(wire_of(profile->shape));
        shell.Build();
        if (!shell.IsDone()) throw Standard_Failure("pipe");
        shell.MakeSolid();
        return wrap(shell.Shape());
    });
}

CadShape *cad_loft(const CadShape *const *profiles, int32_t count, int32_t solid, int32_t ruled) {
    return guard("Loft", [&]() -> CadShape * {
        if (count < 2) throw Standard_Failure("needs two profiles");
        BRepOffsetAPI_ThruSections ts(solid != 0, ruled != 0);
        for (int32_t i = 0; i < count; i++) {
            const TopoDS_Shape &s = profiles[i]->shape;
            if (s.ShapeType() == TopAbs_VERTEX) {
                ts.AddVertex(TopoDS::Vertex(s));
            } else {
                TopoDS_Wire w = wire_of(s);
                if (w.IsNull()) throw Standard_Failure("a profile has no outline");
                ts.AddWire(w);
            }
        }
        ts.CheckCompatibility(Standard_True);
        ts.Build();
        if (!ts.IsDone()) throw Standard_Failure("sections");
        return wrap(ts.Shape());
    });
}

CadShape *cad_box(const double o[3], double dx, double dy, double dz) {
    return guard("Box", [&]() {
        // A box dragged the other way: the same box, from the other corner.
        double at[3] = {o[0], o[1], o[2]};
        double size[3] = {dx, dy, dz};
        for (int i = 0; i < 3; i++) {
            need_finite(size[i], "the size isn't a number");
            need_finite(at[i], "the position isn't a number");
            if (size[i] < 0) {
                at[i] += size[i];
                size[i] = -size[i];
            }
            need_size(size[i], "a box needs a size in every direction");
        }
        return wrap(BRepPrimAPI_MakeBox(pnt(at), size[0], size[1], size[2]).Shape());
    });
}

CadShape *cad_cylinder(const double o[3], const double d[3], double r, double h) {
    return guard("Cylinder", [&]() {
        if (!dir_ok(d)) throw Standard_Failure("no direction");
        need_size(r, "a cylinder needs a radius above zero");
        need_size(h, "a cylinder needs a height above zero");
        return wrap(BRepPrimAPI_MakeCylinder(gp_Ax2(pnt(o), dir(d)), r, h).Shape());
    });
}

CadShape *cad_sphere(const double c[3], double r) {
    return guard("Sphere", [&]() {
        need_size(r, "a sphere needs a radius above zero");
        return wrap(BRepPrimAPI_MakeSphere(pnt(c), r).Shape());
    });
}

CadShape *cad_cone(const double o[3], const double d[3], double r1, double r2, double h) {
    return guard("Cone", [&]() {
        if (!dir_ok(d)) throw Standard_Failure("no direction");
        need_size(r1, "a cone's radius can't be below zero", 0.0);
        need_size(r2, "a cone's radius can't be below zero", 0.0);
        if (r1 + r2 < 1e-6) throw Standard_Failure("a cone needs a radius above zero at one end");
        need_size(h, "a cone needs a height above zero");
        return wrap(BRepPrimAPI_MakeCone(gp_Ax2(pnt(o), dir(d)), r1, r2, h).Shape());
    });
}

CadShape *cad_torus(const double o[3], const double d[3], double r1, double r2) {
    return guard("Torus", [&]() {
        if (!dir_ok(d)) throw Standard_Failure("no direction");
        need_size(r2, "a torus needs a tube radius above zero");
        need_size(r1 - r2, "a torus's ring has to be bigger than its tube");
        return wrap(BRepPrimAPI_MakeTorus(gp_Ax2(pnt(o), dir(d)), r1, r2).Shape());
    });
}

CadShape *cad_boolean(const CadShape *a, const CadShape *b, int32_t op) {
    return guard(op == CAD_FUSE ? "Join" : op == CAD_CUT ? "Cut" : "Intersect",
                 [&]() { return wrap(boolean(a->shape, b->shape, op)); });
}

CadShape *cad_compound(const CadShape *const *shapes, int32_t count) {
    return guard("Group", [&]() -> CadShape * {
        BRep_Builder b;
        TopoDS_Compound c;
        b.MakeCompound(c);
        for (int32_t i = 0; i < count; i++)
            if (shapes[i] && !shapes[i]->shape.IsNull()) b.Add(c, shapes[i]->shape);
        return wrap(c);
    });
}

CadShape *cad_fillet(const CadShape *s, const int32_t *edges, int32_t count, double r1, double r2) {
    return guard("Fillet", [&]() -> CadShape * {
        TopTools_IndexedMapOfShape map;
        TopExp::MapShapes(s->shape, TopAbs_EDGE, map);
        BRepFilletAPI_MakeFillet f(s->shape);
        for (int32_t i = 0; i < count; i++) {
            if (edges[i] < 1 || edges[i] > map.Extent()) throw Standard_Failure("an edge is missing");
            const TopoDS_Edge &e = TopoDS::Edge(map(edges[i]));
            if (r2 > 0)
                f.Add(r1, r2, e);
            else
                f.Add(r1, e);
        }
        f.Build();
        if (!f.IsDone()) throw Standard_Failure("the radius doesn't fit");
        return wrap(f.Shape());
    });
}

CadShape *cad_chamfer(const CadShape *s, const int32_t *edges, int32_t count, double d1, double d2) {
    return guard("Chamfer", [&]() -> CadShape * {
        TopTools_IndexedMapOfShape map;
        TopExp::MapShapes(s->shape, TopAbs_EDGE, map);
        TopTools_IndexedDataMapOfShapeListOfShape faces;
        TopExp::MapShapesAndAncestors(s->shape, TopAbs_EDGE, TopAbs_FACE, faces);
        BRepFilletAPI_MakeChamfer c(s->shape);
        for (int32_t i = 0; i < count; i++) {
            if (edges[i] < 1 || edges[i] > map.Extent()) throw Standard_Failure("an edge is missing");
            const TopoDS_Edge &e = TopoDS::Edge(map(edges[i]));
            if (d2 > 0 && faces.Contains(e) && !faces.FindFromKey(e).IsEmpty()) {
                c.Add(d1, d2, e, TopoDS::Face(faces.FindFromKey(e).First()));
            } else {
                c.Add(d1, e);
            }
        }
        c.Build();
        if (!c.IsDone()) throw Standard_Failure("the distance doesn't fit");
        return wrap(c.Shape());
    });
}

CadShape *cad_shell(const CadShape *s, const int32_t *faces, int32_t count, double thickness) {
    return guard("Shell", [&]() -> CadShape * {
        TopTools_IndexedMapOfShape map;
        TopExp::MapShapes(s->shape, TopAbs_FACE, map);
        TopTools_ListOfShape remove;
        for (int32_t i = 0; i < count; i++) {
            if (faces[i] < 1 || faces[i] > map.Extent()) throw Standard_Failure("a face is missing");
            remove.Append(map(faces[i]));
        }
        need_finite(thickness, "the wall thickness isn't a number");
        if (std::fabs(thickness) < 1e-6) throw Standard_Failure("a wall needs a thickness above zero");
        if (thickness > 0) {
            // Walls that grow inward and meet in the middle leave nothing to
            // hollow. OpenCascade 7.9 (the iPad's) builds a broken solid
            // instead of failing, so this is checked here.
            Bnd_Box b;
            BRepBndLib::Add(s->shape, b);
            if (!b.IsVoid()) {
                double x0, y0, z0, x1, y1, z1;
                b.Get(x0, y0, z0, x1, y1, z1);
                double thinnest = std::min(std::min(x1 - x0, y1 - y0), z1 - z0);
                if (2 * thickness >= thinnest) throw Standard_Failure("the wall is too thick for the part");
            }
        }
        BRepOffsetAPI_MakeThickSolid m;
        m.MakeThickSolidByJoin(s->shape, remove, -thickness, 1e-4);
        m.Build();
        if (!m.IsDone()) throw Standard_Failure("the wall is too thick for the part");
        if (!BRepCheck_Analyzer(m.Shape()).IsValid()) throw Standard_Failure("the wall is too thick for the part");
        return wrap(m.Shape());
    });
}

CadShape *cad_draft(const CadShape *s, const int32_t *faces, int32_t count, const double pull[3], const double neutral[3], double angle) {
    return guard("Draft", [&]() -> CadShape * {
        if (count < 1) throw Standard_Failure("pick the faces to draft");
        if (!dir_ok(pull)) throw Standard_Failure("the pull direction is zero");
        TopTools_IndexedMapOfShape map;
        TopExp::MapShapes(s->shape, TopAbs_FACE, map);
        gp_Dir d = dir(pull);
        gp_Pln plane(pnt(neutral), d);
        BRepOffsetAPI_DraftAngle draft(s->shape);
        for (int32_t i = 0; i < count; i++) {
            if (faces[i] < 1 || faces[i] > map.Extent()) throw Standard_Failure("a face is missing");
            draft.Add(TopoDS::Face(map(faces[i])), d, angle, plane);
            if (!draft.AddDone()) throw Standard_Failure("a face can't be drafted (it may be parallel to the neutral plane)");
        }
        draft.Build();
        if (!draft.IsDone()) throw Standard_Failure("the draft didn't work out");
        return wrap(draft.Shape());
    });
}

CadShape *cad_coil(const double origin[3], const double axis[3], double radius, double pitch, double height, double wire_radius, int32_t left_hand) {
    return guard("Coil", [&]() -> CadShape * {
        if (!dir_ok(axis)) throw Standard_Failure("the axis is zero");
        if (!(radius > 0) || !(pitch > 0) || !(height > 0) || !(wire_radius > 0)) throw Standard_Failure("sizes must be above zero");
        if (wire_radius >= radius) throw Standard_Failure("the wire is thicker than the coil");
        if (2 * wire_radius >= pitch) throw Standard_Failure("the turns would touch: make the pitch bigger than the wire");
        gp_Dir z = dir(axis);
        gp_Ax2 a2(pnt(origin), z);
        gp_Ax3 frame(a2);
        Handle(Geom_CylindricalSurface) cs = new Geom_CylindricalSurface(frame, radius);
        double sign = left_hand ? -1 : 1;
        Handle(Geom2d_Line) line = new Geom2d_Line(gp_Pnt2d(0, 0), gp_Dir2d(sign * 2 * M_PI, pitch));
        double plen = height / pitch * std::hypot(2 * M_PI, pitch);
        TopoDS_Edge helix = BRepBuilderAPI_MakeEdge(line, cs, 0, plen).Edge();
        BRepLib::BuildCurves3d(helix);
        TopoDS_Wire spine = BRepBuilderAPI_MakeWire(helix).Wire();
        gp_XYZ x = frame.XDirection().XYZ(), y = frame.YDirection().XYZ();
        gp_Pnt start(pnt(origin).XYZ() + x * radius);
        gp_Dir tangent(y * (sign * 2 * M_PI * radius) + z.XYZ() * pitch);
        gp_Circ c(gp_Ax2(start, tangent), wire_radius);
        TopoDS_Wire profile = BRepBuilderAPI_MakeWire(BRepBuilderAPI_MakeEdge(c).Edge()).Wire();
        BRepOffsetAPI_MakePipeShell pipe(spine);
        pipe.SetMode(z);
        pipe.Add(profile);
        pipe.Build();
        if (!pipe.IsDone() || !pipe.MakeSolid()) throw Standard_Failure("couldn't sweep the coil");
        TopoDS_Shape r = pipe.Shape();
        GProp_GProps g;
        BRepGProp::VolumeProperties(r, g);
        if (g.Mass() < 0) r.Reverse();
        return wrap(r);
    });
}

CadShape *cad_rib(const CadShape *body, const CadShape *wire, const CadPlane *plane, double thickness) {
    return guard("Rib", [&]() -> CadShape * {
        if (!(thickness > 0)) throw Standard_Failure("the thickness must be above zero");
        TopoDS_Wire w = wire_of(wire->shape);
        if (w.IsNull()) throw Standard_Failure("the rib needs an open curve");
        gp_Ax3 ax = axes(*plane);
        Handle(Geom_Plane) pl = new Geom_Plane(ax);
        gp_Vec half = gp_Vec(ax.Direction()) * (thickness / 2);
        // Which side gets filled follows the curve's direction and the plane's normal, so build both
        // and keep the smaller web: the other one fills out to the far side.
        GProp_GProps g0;
        BRepGProp::VolumeProperties(body->shape, g0);
        TopoDS_Shape r;
        double best = 0;
        for (int pass = 0; pass < 2; pass++) {
            Handle(Geom_Plane) side = pass ? new Geom_Plane(gp_Ax3(ax.Location(), ax.Direction().Reversed(), ax.XDirection())) : pl;
            BRepFeat_MakeLinearForm form(body->shape, w, side, half, -half, 1, Standard_True);
            form.Perform();
            if (!form.IsDone() || form.Shape().IsNull()) continue;
            GProp_GProps g;
            BRepGProp::VolumeProperties(form.Shape(), g);
            double added = g.Mass() - g0.Mass();
            if (added > 1e-6 && (r.IsNull() || added < best)) {
                r = form.Shape();
                best = added;
            }
        }
        if (r.IsNull()) throw Standard_Failure("the curve's ends must touch the body, with a gap under it to fill");
        return wrap(r);
    });
}

CadShape *cad_thread(const CadShape *s, int32_t face, double pitch, double depth, double length, double offset, int32_t left_hand, int32_t from_end) {
    return guard("Thread", [&]() -> CadShape * {
        TopTools_IndexedMapOfShape map;
        TopExp::MapShapes(s->shape, TopAbs_FACE, map);
        if (face < 1 || face > map.Extent()) throw Standard_Failure("the face is missing");
        TopoDS_Face f = TopoDS::Face(map(face));
        BRepAdaptor_Surface surf(f);
        if (surf.GetType() != GeomAbs_Cylinder) throw Standard_Failure("pick a round face (a shaft or a hole)");
        if (!(pitch > 0.05)) throw Standard_Failure("the pitch is too small");
        gp_Cylinder cyl = surf.Cylinder();
        double R = cyl.Radius();
        double u0, u1, v0, v1;
        BRepTools::UVBounds(f, u0, u1, v0, v1);
        // Outward normal pointing away from the axis means a shaft.
        gp_Pnt at;
        gp_Dir n;
        gp_Pnt mid = surf.Value((u0 + u1) / 2, (v0 + v1) / 2);
        face_normal(f, mid, at, n);
        const gp_Pnt &A = cyl.Axis().Location();
        gp_XYZ D = cyl.Axis().Direction().XYZ();
        gp_XYZ proj = A.XYZ() + D * ((at.XYZ() - A.XYZ()).Dot(D));
        bool external = n.XYZ().Dot(proj - at.XYZ()) < 0;
        if (depth <= 0) depth = 0.6134 * pitch;
        double margin = std::min(0.2, 0.1 * pitch);
        double maxDepth = 0.95 * pitch / (2 * std::tan(M_PI / 6)) - margin;
        if (depth > maxDepth) depth = maxDepth;
        if (!external && depth >= R) throw Standard_Failure("the thread is deeper than the hole");
        if (external && depth >= R * 0.9) depth = R * 0.9;
        double span = v1 - v0;
        if (offset < 0) offset = 0;
        if (length <= 0 || length > span - offset) length = span - offset;
        if (length < pitch) throw Standard_Failure("the face is shorter than one turn");
        // A frame on the cylinder axis, with z up the thread.
        gp_Ax3 ax = cyl.Position();
        double zStart = from_end ? v1 - offset - length : v0 + offset;
        gp_Ax3 frame(ax.Location().Translated(gp_Vec(ax.Direction()) * zStart), ax.Direction(), ax.XDirection());
        // The helix on a cylinder through the groove's tip: u = angle, v = height.
        double tipR = external ? R - depth : R + depth;
        Handle(Geom_CylindricalSurface) helixSurf = new Geom_CylindricalSurface(frame, tipR);
        double turns = length / pitch;
        gp_Dir2d d2(left_hand ? -2 * M_PI : 2 * M_PI, pitch);
        Handle(Geom2d_Line) line = new Geom2d_Line(gp_Pnt2d(0, 0), d2);
        double plen = turns * std::hypot(2 * M_PI, pitch);
        TopoDS_Edge helix = BRepBuilderAPI_MakeEdge(line, helixSurf, 0, plen).Edge();
        BRepLib::BuildCurves3d(helix);
        TopoDS_Wire spine = BRepBuilderAPI_MakeWire(helix).Wire();
        // The groove: a 60 degree V with its tip on the helix, opening outward
        // past the surface so the cut is clean.
        double outR = external ? R + margin : R - margin;
        double half = std::abs(outR - tipR) * std::tan(M_PI / 6);
        gp_Dir x = frame.XDirection(), z = frame.Direction();
        gp_Pnt o = frame.Location();
        auto P = [&](double r, double h) { return gp_Pnt(o.XYZ() + x.XYZ() * r + z.XYZ() * h); };
        BRepBuilderAPI_MakePolygon tri(P(tipR, 0), P(outR, half), P(outR, -half), Standard_True);
        BRepOffsetAPI_MakePipeShell pipe(spine);
        pipe.SetMode(z);
        pipe.Add(tri.Wire());
        pipe.Build();
        if (!pipe.IsDone()) throw Standard_Failure("couldn't sweep the thread");
        if (!pipe.MakeSolid()) throw Standard_Failure("couldn't close the thread");
        TopoDS_Shape groove = pipe.Shape();
        GProp_GProps g;
        BRepGProp::VolumeProperties(groove, g);
        if (g.Mass() < 0) groove.Reverse();
        // No SimplifyResult here: unifying the helical faces can run for minutes.
        BRepAlgoAPI_Cut cut(s->shape, groove);
        if (!cut.IsDone()) throw Standard_Failure("couldn't cut the thread");
        return wrap(cut.Shape());
    });
}

CadShape *cad_offset_face(const CadShape *s, int32_t face, double distance) {
    return guard("Push/pull", [&]() -> CadShape * {
        TopTools_IndexedMapOfShape map;
        TopExp::MapShapes(s->shape, TopAbs_FACE, map);
        if (face < 1 || face > map.Extent()) throw Standard_Failure("the face is missing");
        TopoDS_Face f = TopoDS::Face(map(face));
        GProp_GProps g;
        BRepGProp::SurfaceProperties(f, g);
        gp_Pnt at;
        gp_Dir n;
        face_normal(f, g.CentreOfMass(), at, n);
        if (distance > 0) {
            TopoDS_Shape tool = BRepPrimAPI_MakePrism(f, gp_Vec(n) * distance).Shape();
            return wrap(boolean(s->shape, tool, CAD_FUSE));
        }
        TopoDS_Shape tool = BRepPrimAPI_MakePrism(f, gp_Vec(n) * distance).Shape();
        return wrap(boolean(s->shape, tool, CAD_CUT));
    });
}

static TopoDS_Shape hole_tool(const double point[3], const double d[3], double diameter, double depth, double through_len,
                              double cb_diameter, double cb_depth, double cs_diameter, double cs_angle, double tip_angle) {
    if (!dir_ok(d) || diameter <= 0) throw Standard_Failure("no size");
    gp_Dir n = dir(d);
    const double eps = 0.01;
    gp_Pnt top = pnt(point).Translated(gp_Vec(n) * -eps);
    double r = diameter / 2;
    bool through = depth <= 0;
    double len = through ? through_len : depth;
    TopoDS_Shape tool = BRepPrimAPI_MakeCylinder(gp_Ax2(top, n), r, len + eps).Shape();
    if (!through && tip_angle > 0 && tip_angle < M_PI) {
        double h = r / std::tan(tip_angle / 2);
        gp_Pnt bottom = top.Translated(gp_Vec(n) * (len + eps));
        tool = boolean(tool, BRepPrimAPI_MakeCone(gp_Ax2(bottom, n), r, 0, h).Shape(), CAD_FUSE);
    }
    if (cb_diameter > diameter && cb_depth > 0) {
        tool = boolean(tool, BRepPrimAPI_MakeCylinder(gp_Ax2(top, n), cb_diameter / 2, cb_depth + eps).Shape(), CAD_FUSE);
    } else if (cs_diameter > diameter && cs_angle > 0 && cs_angle < M_PI) {
        double h = (cs_diameter / 2 - r) / std::tan(cs_angle / 2);
        double rtop = cs_diameter / 2 + eps * std::tan(cs_angle / 2);
        tool = boolean(tool, BRepPrimAPI_MakeCone(gp_Ax2(top, n), rtop, r, h + eps).Shape(), CAD_FUSE);
    }
    return tool;
}

CadShape *cad_hole_tool(const double point[3], const double d[3], double diameter, double depth, double through_length,
                        double cb_diameter, double cb_depth, double cs_diameter, double cs_angle, double tip_angle) {
    return guard("Hole", [&]() -> CadShape * {
        return wrap(hole_tool(point, d, diameter, depth, through_length > 0 ? through_length : 1000, cb_diameter,
                              cb_depth, cs_diameter, cs_angle, tip_angle));
    });
}

CadShape *cad_hole(const CadShape *s, const double point[3], const double d[3], double diameter, double depth,
                   double cb_diameter, double cb_depth, double cs_diameter, double cs_angle, double tip_angle) {
    return guard("Hole", [&]() -> CadShape * {
        TopoDS_Shape tool = hole_tool(point, d, diameter, depth, 2 * diagonal(s->shape) + 1, cb_diameter, cb_depth,
                                      cs_diameter, cs_angle, tip_angle);
        return wrap(boolean(s->shape, tool, CAD_CUT));
    });
}

CadShape *cad_transform(const CadShape *s, const double m[12]) {
    return guard("Move", [&]() -> CadShape * {
        // Orthonormal with a uniform scale: an exact gp_Trsf; anything else
        // goes through the general transform (which converts to B-splines).
        double c0 = m[0] * m[0] + m[4] * m[4] + m[8] * m[8];
        double c1 = m[1] * m[1] + m[5] * m[5] + m[9] * m[9];
        double c2 = m[2] * m[2] + m[6] * m[6] + m[10] * m[10];
        double d01 = m[0] * m[1] + m[4] * m[5] + m[8] * m[9];
        double d02 = m[0] * m[2] + m[4] * m[6] + m[8] * m[10];
        double d12 = m[1] * m[2] + m[5] * m[6] + m[9] * m[10];
        bool rigid = std::fabs(c0 - c1) < 1e-9 * c0 && std::fabs(c0 - c2) < 1e-9 * c0 && std::fabs(d01) < 1e-9 * c0 &&
                     std::fabs(d02) < 1e-9 * c0 && std::fabs(d12) < 1e-9 * c0;
        if (rigid) {
            double sc = std::sqrt(c0);
            gp_Trsf t;
            t.SetValues(m[0] / sc, m[1] / sc, m[2] / sc, m[3], m[4] / sc, m[5] / sc, m[6] / sc, m[7], m[8] / sc,
                        m[9] / sc, m[10] / sc, m[11]);
            if (std::fabs(sc - 1) > 1e-12) {
                gp_Trsf scale;
                scale.SetScale(gp_Pnt(m[3], m[7], m[11]), sc);
                t = scale * t;
            }
            return wrap(BRepBuilderAPI_Transform(s->shape, t, true).Shape());
        }
        gp_GTrsf g;
        g.SetValue(1, 1, m[0]);
        g.SetValue(1, 2, m[1]);
        g.SetValue(1, 3, m[2]);
        g.SetValue(1, 4, m[3]);
        g.SetValue(2, 1, m[4]);
        g.SetValue(2, 2, m[5]);
        g.SetValue(2, 3, m[6]);
        g.SetValue(2, 4, m[7]);
        g.SetValue(3, 1, m[8]);
        g.SetValue(3, 2, m[9]);
        g.SetValue(3, 3, m[10]);
        g.SetValue(3, 4, m[11]);
        return wrap(BRepBuilderAPI_GTransform(s->shape, g, true).Shape());
    });
}

CadShape *cad_mirror(const CadShape *s, const double p[3], const double n[3]) {
    return guard("Mirror", [&]() -> CadShape * {
        gp_Trsf t;
        t.SetMirror(gp_Ax2(pnt(p), dir(n)));
        return wrap(BRepBuilderAPI_Transform(s->shape, t, true).Shape());
    });
}

CadShape *cad_scale(const CadShape *s, const double c[3], double factor) {
    return guard("Scale", [&]() -> CadShape * {
        if (!(factor > 0)) throw Standard_Failure("scale must be positive");
        gp_Trsf t;
        t.SetScale(pnt(c), factor);
        return wrap(BRepBuilderAPI_Transform(s->shape, t, true).Shape());
    });
}

CadShape *cad_section_cut(const CadShape *s, const double p[3], const double n[3]) {
    return guard("Section", [&]() -> CadShape * {
        gp_Dir nd = dir(n);
        double size = 2 * diagonal(s->shape) + 10;
        gp_Pnt keep = pnt(p).Translated(gp_Vec(nd) * -1.0);
        TopoDS_Shape half = BRepPrimAPI_MakeHalfSpace(big_plane(pnt(p), nd, size), keep).Solid();
        return wrap(boolean(s->shape, half, CAD_COMMON));
    });
}

CadShape *cad_section_curves(const CadShape *s, const double p[3], const double n[3]) {
    return guard("Section", [&]() -> CadShape * {
        BRepAlgoAPI_Section sec(s->shape, gp_Pln(pnt(p), dir(n)), Standard_False);
        sec.ComputePCurveOn1(Standard_True);
        sec.Approximation(Standard_True);
        sec.Build();
        if (!sec.IsDone()) throw Standard_Failure("section");
        return wrap(sec.Shape());
    });
}

CadShape *cad_split(const CadShape *s, const double p[3], const double n[3]) {
    return guard("Split", [&]() -> CadShape * {
        BRepAlgoAPI_Splitter split;
        TopTools_ListOfShape args, tools;
        args.Append(s->shape);
        tools.Append(big_plane(pnt(p), dir(n), 2 * diagonal(s->shape) + 10));
        split.SetArguments(args);
        split.SetTools(tools);
        split.Build();
        if (!split.IsDone()) throw Standard_Failure("split");
        return wrap(split.Shape());
    });
}

CadShape *cad_thicken(const CadShape *s, double thickness) {
    return guard("Thicken", [&]() -> CadShape * {
        BRepOffsetAPI_MakeThickSolid m;
        m.MakeThickSolidBySimple(s->shape, thickness);
        m.Build();
        if (!m.IsDone()) throw Standard_Failure("thicken");
        return wrap(m.Shape());
    });
}

CadShape *cad_sew(const CadShape *const *shapes, int32_t count, double tolerance, int32_t make_solid) {
    return guard("Sew", [&]() -> CadShape * {
        if (count < 1) throw Standard_Failure("nothing to sew");
        BRepBuilderAPI_Sewing sew(tolerance > 0 ? tolerance : 1e-3);
        for (int32_t i = 0; i < count; i++) sew.Add(shapes[i]->shape);
        sew.Perform();
        TopoDS_Shape out = sew.SewedShape();
        if (out.IsNull()) throw Standard_Failure("the faces don't meet");
        if (make_solid) {
            for (TopExp_Explorer e(out, TopAbs_SHELL); e.More(); e.Next()) {
                const TopoDS_Shell &shell = TopoDS::Shell(e.Current());
                if (!BRep_Tool::IsClosed(shell)) continue;
                BRepBuilderAPI_MakeSolid ms(shell);
                if (!ms.IsDone()) continue;
                ShapeFix_Solid fix(ms.Solid());
                fix.Perform();
                TopoDS_Shape solid = fix.Solid();
                GProp_GProps g;
                BRepGProp::VolumeProperties(solid, g);
                if (g.Mass() < 0) solid.Reverse();
                return wrap(solid);
            }
        }
        return wrap(out);
    });
}

CadShape *cad_fill(const CadShape *const *shapes, const int32_t *edges, int32_t count) {
    return guard("Patch", [&]() -> CadShape * {
        if (count < 1) throw Standard_Failure("pick the boundary edges");
        BRepOffsetAPI_MakeFilling fill;
        for (int32_t i = 0; i < count; i++) {
            TopTools_IndexedMapOfShape map;
            TopExp::MapShapes(shapes[i]->shape, TopAbs_EDGE, map);
            if (edges[i] < 1 || edges[i] > map.Extent()) throw Standard_Failure("an edge is missing");
            fill.Add(TopoDS::Edge(map(edges[i])), GeomAbs_C0);
        }
        fill.Build();
        if (!fill.IsDone()) throw Standard_Failure("the edges don't close a loop");
        return wrap(fill.Shape());
    });
}

int32_t cad_is_surface(const CadShape *s) {
    if (!s || s->shape.IsNull()) return 0;
    TopExp_Explorer solids(s->shape, TopAbs_SOLID);
    if (solids.More()) return 0;
    TopExp_Explorer faces(s->shape, TopAbs_FACE);
    return faces.More() ? 1 : 0;
}

int32_t cad_face_count(const CadShape *s) {
    if (!s || s->shape.IsNull()) return 0;
    TopTools_IndexedMapOfShape map;
    TopExp::MapShapes(s->shape, TopAbs_FACE, map);
    return map.Extent();
}

int32_t cad_edge_count(const CadShape *s) {
    if (!s || s->shape.IsNull()) return 0;
    TopTools_IndexedMapOfShape map;
    TopExp::MapShapes(s->shape, TopAbs_EDGE, map);
    return map.Extent();
}

int32_t cad_vertex_count(const CadShape *s) {
    if (!s || s->shape.IsNull()) return 0;
    TopTools_IndexedMapOfShape map;
    TopExp::MapShapes(s->shape, TopAbs_VERTEX, map);
    return map.Extent();
}

int32_t cad_face_info(const CadShape *s, int32_t face, CadFaceInfo *out) {
    return guard_int("Face", [&]() -> int32_t {
        std::memset(out, 0, sizeof(*out));
        TopTools_IndexedMapOfShape map;
        TopExp::MapShapes(s->shape, TopAbs_FACE, map);
        if (face < 1 || face > map.Extent()) return 0;
        TopoDS_Face f = TopoDS::Face(map(face));
        GProp_GProps g;
        BRepGProp::SurfaceProperties(f, g);
        out->area = g.Mass();
        gp_Pnt at;
        gp_Dir n;
        face_normal(f, g.CentreOfMass(), at, n);
        out3(out->centroid, g.CentreOfMass().XYZ());
        out3(out->normal, n.XYZ());
        BRepAdaptor_Surface surf(f, Standard_False);
        switch (surf.GetType()) {
            case GeomAbs_Plane: {
                out->planar = 1;
                gp_Pln pl = surf.Plane();
                out3(out->plane.origin, at.XYZ());
                out3(out->plane.normal, n.XYZ());
                gp_Dir x = pl.Position().XDirection();
                out3(out->plane.xdir, x.XYZ());
                break;
            }
            case GeomAbs_Cylinder: {
                out->cylindrical = 1;
                gp_Cylinder c = surf.Cylinder();
                out3(out->axis_origin, c.Location().XYZ());
                out3(out->axis_dir, c.Axis().Direction().XYZ());
                out->radius = c.Radius();
                break;
            }
            case GeomAbs_Cone: {
                gp_Cone c = surf.Cone();
                out3(out->axis_origin, c.Location().XYZ());
                out3(out->axis_dir, c.Axis().Direction().XYZ());
                out->radius = c.RefRadius();
                break;
            }
            default:
                break;
        }
        return 1;
    });
}

int32_t cad_edge_info(const CadShape *s, int32_t edge, CadEdgeInfo *out) {
    return guard_int("Edge", [&]() -> int32_t {
        std::memset(out, 0, sizeof(*out));
        TopTools_IndexedMapOfShape map;
        TopExp::MapShapes(s->shape, TopAbs_EDGE, map);
        if (edge < 1 || edge > map.Extent()) return 0;
        TopoDS_Edge e = TopoDS::Edge(map(edge));
        if (BRep_Tool::Degenerated(e)) return 0;
        BRepAdaptor_Curve c(e);
        double f = c.FirstParameter(), l = c.LastParameter();
        out->length = GCPnts_AbscissaPoint::Length(c);
        GCPnts_AbscissaPoint mid(c, out->length / 2, f);
        double tm = mid.IsDone() ? mid.Parameter() : (f + l) / 2;
        gp_Pnt p;
        gp_Vec v;
        c.D1(tm, p, v);
        out3(out->mid, p.XYZ());
        if (v.Magnitude() > 1e-12) out3(out->tangent, v.Normalized().XYZ());
        out3(out->start, c.Value(f).XYZ());
        out3(out->end, c.Value(l).XYZ());
        out->closed = c.Value(f).Distance(c.Value(l)) < 1e-7;
        out->seam = is_seam(s->shape, e);
        switch (c.GetType()) {
            case GeomAbs_Line:
                out->kind = 0;
                break;
            case GeomAbs_Circle: {
                out->kind = 1;
                gp_Circ ci = c.Circle();
                out3(out->center, ci.Location().XYZ());
                out3(out->axis, ci.Axis().Direction().XYZ());
                out->radius = ci.Radius();
                break;
            }
            default:
                out->kind = 2;
        }
        return 1;
    });
}

int32_t cad_vertex_point(const CadShape *s, int32_t vertex, double o[3]) {
    return guard_int("Vertex", [&]() -> int32_t {
        TopTools_IndexedMapOfShape map;
        TopExp::MapShapes(s->shape, TopAbs_VERTEX, map);
        if (vertex < 1 || vertex > map.Extent()) return 0;
        out3(o, BRep_Tool::Pnt(TopoDS::Vertex(map(vertex))).XYZ());
        return 1;
    });
}

int32_t cad_face_edges(const CadShape *s, int32_t face, int32_t *out, int32_t cap) {
    return guard_int("Face", [&]() -> int32_t {
        TopTools_IndexedMapOfShape faces, edges;
        TopExp::MapShapes(s->shape, TopAbs_FACE, faces);
        TopExp::MapShapes(s->shape, TopAbs_EDGE, edges);
        if (face < 1 || face > faces.Extent()) return 0;
        TopTools_IndexedMapOfShape mine;
        TopExp::MapShapes(faces(face), TopAbs_EDGE, mine);
        int32_t n = 0;
        for (int i = 1; i <= mine.Extent() && n < cap; i++) {
            int idx = edges.FindIndex(mine(i));
            if (idx > 0) out[n++] = idx;
        }
        return n;
    });
}

CadShape *cad_sub_face(const CadShape *s, int32_t face) {
    return guard("Face", [&]() -> CadShape * {
        TopTools_IndexedMapOfShape map;
        TopExp::MapShapes(s->shape, TopAbs_FACE, map);
        if (face < 1 || face > map.Extent()) throw Standard_Failure("the face is missing");
        return wrap(map(face));
    });
}

CadShape *cad_sub_edge(const CadShape *s, int32_t edge) {
    return guard("Edge", [&]() -> CadShape * {
        TopTools_IndexedMapOfShape map;
        TopExp::MapShapes(s->shape, TopAbs_EDGE, map);
        if (edge < 1 || edge > map.Extent()) throw Standard_Failure("the edge is missing");
        return wrap(map(edge));
    });
}

CadShape *cad_point(const double p[3]) {
    return guard("Point", [&]() { return wrap(BRepBuilderAPI_MakeVertex(pnt(p)).Vertex()); });
}

CadMesh *cad_mesh(const CadShape *s, double lin, double ang) {
    g_error.clear();
    try {
        if (!s || s->shape.IsNull()) throw Standard_Failure("nothing to draw");
        BRepMesh_IncrementalMesh mesher(s->shape, lin, Standard_False, ang, Standard_True);
        std::vector<float> pos, nor, epts;
        std::vector<uint32_t> idx;
        std::vector<int32_t> tface, estarts;
        TopTools_IndexedMapOfShape faces;
        TopExp::MapShapes(s->shape, TopAbs_FACE, faces);
        for (int fi = 1; fi <= faces.Extent(); fi++) {
            TopoDS_Face f = TopoDS::Face(faces(fi));
            TopLoc_Location loc;
            Handle(Poly_Triangulation) tri = BRep_Tool::Triangulation(f, loc);
            if (tri.IsNull()) continue;
            gp_Trsf tr = loc.Transformation();
            uint32_t base = (uint32_t)(pos.size() / 3);
            int nn = tri->NbNodes();
            for (int i = 1; i <= nn; i++) {
                gp_Pnt p = tri->Node(i).Transformed(tr);
                pos.push_back((float)p.X());
                pos.push_back((float)p.Y());
                pos.push_back((float)p.Z());
            }
            std::vector<double> acc((size_t)nn * 3, 0.0);
            bool rev = f.Orientation() == TopAbs_REVERSED;
            for (int t = 1; t <= tri->NbTriangles(); t++) {
                int a, b, c;
                tri->Triangle(t).Get(a, b, c);
                if (rev) std::swap(b, c);
                idx.push_back(base + a - 1);
                idx.push_back(base + b - 1);
                idx.push_back(base + c - 1);
                tface.push_back(fi);
                const float *pa = &pos[(base + a - 1) * 3], *pb = &pos[(base + b - 1) * 3], *pc = &pos[(base + c - 1) * 3];
                double ux = pb[0] - pa[0], uy = pb[1] - pa[1], uz = pb[2] - pa[2];
                double vx = pc[0] - pa[0], vy = pc[1] - pa[1], vz = pc[2] - pa[2];
                double nx = uy * vz - uz * vy, ny = uz * vx - ux * vz, nz = ux * vy - uy * vx;
                for (int k : {a, b, c}) {
                    acc[(k - 1) * 3] += nx;
                    acc[(k - 1) * 3 + 1] += ny;
                    acc[(k - 1) * 3 + 2] += nz;
                }
            }
            for (int i = 0; i < nn; i++) {
                double x = acc[i * 3], y = acc[i * 3 + 1], z = acc[i * 3 + 2];
                double l = std::sqrt(x * x + y * y + z * z);
                if (l < 1e-20) l = 1, z = 1;
                nor.push_back((float)(x / l));
                nor.push_back((float)(y / l));
                nor.push_back((float)(z / l));
            }
        }
        TopTools_IndexedMapOfShape edges;
        TopExp::MapShapes(s->shape, TopAbs_EDGE, edges);
        TopTools_IndexedDataMapOfShapeListOfShape edge_faces;
        TopExp::MapShapesAndAncestors(s->shape, TopAbs_EDGE, TopAbs_FACE, edge_faces);
        for (int ei = 1; ei <= edges.Extent(); ei++) {
            estarts.push_back((int32_t)(epts.size() / 3));
            TopoDS_Edge e = TopoDS::Edge(edges(ei));
            if (BRep_Tool::Degenerated(e)) continue;
            bool seam = false;
            if (edge_faces.Contains(e))
                for (TopTools_ListIteratorOfListOfShape it(edge_faces.FindFromKey(e)); it.More(); it.Next())
                    if (BRep_Tool::IsClosed(e, TopoDS::Face(it.Value()))) seam = true;
            if (seam) continue;
            BRepAdaptor_Curve c(e);
            GCPnts_TangentialDeflection sample(c, ang, lin);
            for (int i = 1; i <= sample.NbPoints(); i++) {
                gp_Pnt p = sample.Value(i);
                epts.push_back((float)p.X());
                epts.push_back((float)p.Y());
                epts.push_back((float)p.Z());
            }
        }
        estarts.push_back((int32_t)(epts.size() / 3));

        CadMesh *m = (CadMesh *)std::calloc(1, sizeof(CadMesh));
        auto dup = [](const void *src, size_t bytes) {
            void *d = std::malloc(bytes ? bytes : 1);
            if (bytes) std::memcpy(d, src, bytes);
            return d;
        };
        m->vertex_count = (int32_t)(pos.size() / 3);
        m->triangle_count = (int32_t)(idx.size() / 3);
        m->positions = (float *)dup(pos.data(), pos.size() * sizeof(float));
        m->normals = (float *)dup(nor.data(), nor.size() * sizeof(float));
        m->indices = (uint32_t *)dup(idx.data(), idx.size() * sizeof(uint32_t));
        m->triangle_face = (int32_t *)dup(tface.data(), tface.size() * sizeof(int32_t));
        m->edge_count = edges.Extent();
        m->edge_point_count = (int32_t)(epts.size() / 3);
        m->edge_points = (float *)dup(epts.data(), epts.size() * sizeof(float));
        m->edge_starts = (int32_t *)dup(estarts.data(), estarts.size() * sizeof(int32_t));
        return m;
    } catch (const Standard_Failure &e) {
        set_error(std::string("Drawing failed: ") + (e.GetMessageString() ? e.GetMessageString() : ""));
    } catch (...) {
        set_error("Drawing failed");
    }
    return nullptr;
}

void cad_mesh_free(CadMesh *m) {
    if (!m) return;
    std::free(m->positions);
    std::free(m->normals);
    std::free(m->indices);
    std::free(m->triangle_face);
    std::free(m->edge_points);
    std::free(m->edge_starts);
    std::free(m);
}

namespace {
void collect_lines(const TopoDS_Shape &c, int kind, double deflection, std::vector<double> &pts,
                   std::vector<int32_t> &starts, std::vector<int32_t> &kinds) {
    if (c.IsNull()) return;
    for (TopExp_Explorer ex(c, TopAbs_EDGE); ex.More(); ex.Next()) {
        TopoDS_Edge e = TopoDS::Edge(ex.Current());
        if (BRep_Tool::Degenerated(e)) continue;
        BRepAdaptor_Curve curve(e);
        size_t before = pts.size();
        if (curve.GetType() == GeomAbs_Line) {
            gp_Pnt a = curve.Value(curve.FirstParameter()), b = curve.Value(curve.LastParameter());
            pts.insert(pts.end(), {a.X(), a.Y(), b.X(), b.Y()});
        } else {
            GCPnts_TangentialDeflection sample(curve, 0.1, deflection);
            for (int i = 1; i <= sample.NbPoints(); i++) {
                gp_Pnt p = sample.Value(i);
                pts.push_back(p.X());
                pts.push_back(p.Y());
            }
        }
        if (pts.size() - before >= 4) {
            starts.push_back((int32_t)(pts.size() / 2));
            kinds.push_back(kind);
        } else {
            pts.resize(before);
        }
    }
}
}  // namespace

CadDrawing *cad_hlr(const CadShape *s, const double dir[3], const double up[3], double deflection, int32_t with_hidden) {
    g_error.clear();
    quiet();
    try {
        if (!s || s->shape.IsNull()) {
            set_error("Nothing to draw");
            return nullptr;
        }
        gp_Vec z(-dir[0], -dir[1], -dir[2]);
        gp_Vec y(up[0], up[1], up[2]);
        gp_Vec x = y.Crossed(z);
        if (z.Magnitude() < 1e-12 || x.Magnitude() < 1e-12) {
            set_error("The view direction and up direction can't be parallel");
            return nullptr;
        }
        HLRAlgo_Projector projector(gp_Ax2(gp_Pnt(0, 0, 0), gp_Dir(z), gp_Dir(x)));
        Handle(HLRBRep_Algo) algo = new HLRBRep_Algo();
        algo->Add(s->shape);
        algo->Projector(projector);
        algo->Update();
        algo->Hide();
        HLRBRep_HLRToShape out(algo);
        std::vector<double> pts;
        std::vector<int32_t> starts{0}, kinds;
        collect_lines(out.VCompound(), 0, deflection, pts, starts, kinds);
        collect_lines(out.Rg1LineVCompound(), 1, deflection, pts, starts, kinds);
        collect_lines(out.OutLineVCompound(), 2, deflection, pts, starts, kinds);
        int32_t visible = (int32_t)kinds.size();
        if (with_hidden) {
            collect_lines(out.HCompound(), 0, deflection, pts, starts, kinds);
            collect_lines(out.OutLineHCompound(), 2, deflection, pts, starts, kinds);
        }
        CadDrawing *d = (CadDrawing *)std::calloc(1, sizeof(CadDrawing));
        d->visible_count = visible;
        d->hidden_count = (int32_t)kinds.size() - visible;
        d->point_count = (int32_t)(pts.size() / 2);
        d->points = (double *)std::malloc(sizeof(double) * (pts.size() + 1));
        d->starts = (int32_t *)std::malloc(sizeof(int32_t) * starts.size());
        d->kinds = (int32_t *)std::malloc(sizeof(int32_t) * (kinds.size() + 1));
        if (!pts.empty()) std::memcpy(d->points, pts.data(), sizeof(double) * pts.size());
        std::memcpy(d->starts, starts.data(), sizeof(int32_t) * starts.size());
        if (!kinds.empty()) std::memcpy(d->kinds, kinds.data(), sizeof(int32_t) * kinds.size());
        return d;
    } catch (const Standard_Failure &e) {
        const char *m = e.GetMessageString();
        set_error(std::string("Drawing view failed") + (m && *m ? std::string(": ") + m : std::string()));
    } catch (...) {
        set_error("Drawing view failed");
    }
    return nullptr;
}

void cad_drawing_free(CadDrawing *d) {
    if (!d) return;
    std::free(d->points);
    std::free(d->starts);
    std::free(d->kinds);
    std::free(d);
}

int32_t cad_properties(const CadShape *s, CadProperties *out) {
    return guard_int("Measure", [&]() -> int32_t {
        std::memset(out, 0, sizeof(*out));
        GProp_GProps vol, area;
        BRepGProp::VolumeProperties(s->shape, vol);
        BRepGProp::SurfaceProperties(s->shape, area);
        out->volume = vol.Mass();
        out->area = area.Mass();
        gp_Pnt c = std::fabs(vol.Mass()) > 1e-12 ? vol.CentreOfMass() : area.CentreOfMass();
        out3(out->center, c.XYZ());
        Bnd_Box b;
        BRepBndLib::AddOptimal(s->shape, b, Standard_False, Standard_False);
        if (!b.IsVoid()) {
            double x0, y0, z0, x1, y1, z1;
            b.Get(x0, y0, z0, x1, y1, z1);
            out->bbox_min[0] = x0;
            out->bbox_min[1] = y0;
            out->bbox_min[2] = z0;
            out->bbox_max[0] = x1;
            out->bbox_max[1] = y1;
            out->bbox_max[2] = z1;
        }
        return 1;
    });
}

int32_t cad_bounds(const CadShape *s, double lo[3], double hi[3]) {
    return guard_int("Measure", [&]() -> int32_t {
        // The quick box (from the geometry's own bounds, slightly loose)
        // is enough for sizing "through all"; no volume integration.
        Bnd_Box b;
        BRepBndLib::Add(s->shape, b, Standard_False);
        if (b.IsVoid()) return 0;
        b.Get(lo[0], lo[1], lo[2], hi[0], hi[1], hi[2]);
        return 1;
    });
}

double cad_distance(const CadShape *a, const CadShape *b, double p1[3], double p2[3]) {
    g_error.clear();
    try {
        BRepExtrema_DistShapeShape d(a->shape, b->shape);
        if (!d.IsDone() || d.NbSolution() < 1) {
            set_error("Couldn't measure that");
            return -1;
        }
        out3(p1, d.PointOnShape1(1).XYZ());
        out3(p2, d.PointOnShape2(1).XYZ());
        return d.Value();
    } catch (...) {
        set_error("Couldn't measure that");
        return -1;
    }
}

int32_t cad_write_step(const CadShape *const *shapes, const char *const *names, int32_t count, const char *path) {
    (void)names;
    return guard_int("STEP export", [&]() -> int32_t {
        STEPControl_Writer w;
        Interface_Static::SetCVal("write.step.unit", "MM");
        Interface_Static::SetCVal("write.step.schema", "AP214IS");
        for (int32_t i = 0; i < count; i++) {
            if (w.Transfer(shapes[i]->shape, STEPControl_AsIs) != IFSelect_RetDone) throw Standard_Failure("transfer");
        }
        if (w.Write(path) != IFSelect_RetDone) throw Standard_Failure("couldn't write the file");
        return 1;
    });
}

CadShape *cad_read_step(const char *path) {
    return guard("STEP import", [&]() -> CadShape * {
        STEPControl_Reader r;
        if (r.ReadFile(path) != IFSelect_RetDone) throw Standard_Failure("not a STEP file");
        r.TransferRoots();
        return wrap(r.OneShape());
    });
}

int32_t cad_write_stl(const CadShape *s, const char *path, double deflection) {
    return guard_int("STL export", [&]() -> int32_t {
        BRepMesh_IncrementalMesh mesh(s->shape, deflection, Standard_False, 0.3, Standard_True);
        StlAPI_Writer w;
        w.ASCIIMode() = Standard_False;
        if (!w.Write(s->shape, path)) throw Standard_Failure("couldn't write the file");
        return 1;
    });
}

CadShape *cad_read_brep(const char *path) {
    return guard("Open", [&]() -> CadShape * {
        TopoDS_Shape s;
        BRep_Builder b;
        if (!BRepTools::Read(s, path, b)) throw Standard_Failure("not a BREP file");
        return wrap(s);
    });
}

int32_t cad_write_brep(const CadShape *s, const char *path) {
    return guard_int("Save", [&]() -> int32_t { return BRepTools::Write(s->shape, path) ? 1 : 0; });
}

}  // extern "C"

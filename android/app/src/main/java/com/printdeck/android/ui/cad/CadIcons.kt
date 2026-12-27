package com.printdeck.android.ui.cad

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.ui.graphics.vector.ImageVector
import com.printdeck.android.model.cad.FeatureKind
import com.printdeck.android.model.cad.NewFeature

// Symbols and one-line descriptions for the CAD tools, as the iPad's
// CadToolStrip.swift.

val NewFeature.summary: String get() = when (this) {
    NewFeature.EXTRUDE -> "Pull a sketch region straight out into a solid, or cut it into one."
    NewFeature.REVOLVE -> "Spin a sketch region around an axis into a solid."
    NewFeature.SWEEP -> "Move a sketch region along a path to make a solid."
    NewFeature.LOFT -> "Blend between regions in two or more sketches."
    NewFeature.HOLE -> "Drill a plain, counterbored or countersunk hole into a face."
    NewFeature.THREAD -> "Model a screw thread on a shaft or inside a hole."
    NewFeature.RIB -> "Add a thin wall from a sketch line to support a part."
    NewFeature.FILLET -> "Round the selected edges."
    NewFeature.CHAMFER -> "Bevel the selected edges."
    NewFeature.SHELL -> "Hollow a body out, leaving walls of a set thickness."
    NewFeature.DRAFT -> "Tilt faces so a part comes out of a mould."
    NewFeature.PUSH_PULL -> "Move a face in or out to change a body's size."
    NewFeature.PATTERN -> "Repeat features or bodies in a row, grid or circle."
    NewFeature.MIRROR -> "Copy features or bodies to the other side of a plane."
    NewFeature.COMBINE -> "Join, cut or intersect bodies."
    NewFeature.SPLIT -> "Cut a body in two with a plane or face."
    NewFeature.MOVE -> "Move, turn or copy bodies."
    NewFeature.BOX -> "A box of a set width, depth and height."
    NewFeature.CYLINDER -> "A cylinder of a set diameter and height."
    NewFeature.SPHERE -> "A sphere of a set diameter."
    NewFeature.CONE -> "A cone or truncated cone."
    NewFeature.TORUS -> "A ring with a round cross-section."
    NewFeature.COIL -> "A spring: a wire wound around an axis."
    NewFeature.PLANE -> "A reference plane to sketch on, offset or angled."
    NewFeature.JOINT -> "Fix one body against another, or let it slide or turn."
    NewFeature.SHEET_METAL -> "A flat plate with bent flanges, and its flat pattern."
    NewFeature.SURFACE_EXTRUDE -> "Pull a sketch curve out into a thin surface."
    NewFeature.SURFACE_REVOLVE -> "Spin a sketch curve into a surface."
    NewFeature.SURFACE_LOFT -> "Blend a surface between curves."
    NewFeature.PATCH -> "Fill an opening bounded by edges with a surface."
    NewFeature.SEW -> "Join surfaces along their edges, into a solid if they close."
    NewFeature.THICKEN -> "Give a surface a thickness to make a solid."
}

val NewFeature.group: String get() = when (this) {
    NewFeature.EXTRUDE, NewFeature.REVOLVE, NewFeature.SWEEP, NewFeature.LOFT, NewFeature.HOLE, NewFeature.THREAD, NewFeature.RIB -> "Create"
    NewFeature.BOX, NewFeature.CYLINDER, NewFeature.SPHERE, NewFeature.CONE, NewFeature.TORUS, NewFeature.COIL -> "Primitives"
    NewFeature.FILLET, NewFeature.CHAMFER, NewFeature.SHELL, NewFeature.DRAFT, NewFeature.PUSH_PULL, NewFeature.SPLIT, NewFeature.COMBINE, NewFeature.MOVE -> "Modify"
    NewFeature.PATTERN, NewFeature.MIRROR -> "Pattern"
    NewFeature.SURFACE_EXTRUDE, NewFeature.SURFACE_REVOLVE, NewFeature.SURFACE_LOFT, NewFeature.PATCH, NewFeature.SEW, NewFeature.THICKEN -> "Surface"
    NewFeature.SHEET_METAL -> "Sheet metal"
    NewFeature.PLANE, NewFeature.JOINT -> "Construct"
}

val NEW_FEATURE_GROUPS = listOf("Create", "Modify", "Pattern", "Primitives", "Surface", "Sheet metal", "Construct")

val NewFeature.icon: ImageVector get() = when (this) {
    NewFeature.EXTRUDE -> Icons.Outlined.Upload
    NewFeature.REVOLVE -> Icons.Outlined.Autorenew
    NewFeature.SWEEP -> Icons.Outlined.Gesture
    NewFeature.LOFT -> Icons.Outlined.Layers
    NewFeature.HOLE -> Icons.Outlined.RadioButtonChecked
    NewFeature.THREAD -> Icons.Outlined.Texture
    NewFeature.RIB -> Icons.Outlined.ViewWeek
    NewFeature.FILLET -> Icons.Outlined.RoundedCorner
    NewFeature.CHAMFER -> Icons.Outlined.Crop
    NewFeature.SHELL -> Icons.Outlined.CheckBoxOutlineBlank
    NewFeature.DRAFT -> Icons.Outlined.ChangeHistory
    NewFeature.PUSH_PULL -> Icons.Outlined.UnfoldMore
    NewFeature.PATTERN -> Icons.Outlined.GridView
    NewFeature.MIRROR -> Icons.Outlined.Flip
    NewFeature.COMBINE -> Icons.Outlined.JoinInner
    NewFeature.SPLIT -> Icons.Outlined.ContentCut
    NewFeature.MOVE -> Icons.Outlined.OpenWith
    NewFeature.BOX -> Icons.Outlined.ViewInAr
    NewFeature.CYLINDER -> Icons.Outlined.Album
    NewFeature.SPHERE -> Icons.Outlined.Circle
    NewFeature.CONE -> Icons.Outlined.Navigation
    NewFeature.TORUS -> Icons.Outlined.DonutLarge
    NewFeature.COIL -> Icons.Outlined.Waves
    NewFeature.PLANE -> Icons.Outlined.Square
    NewFeature.JOINT -> Icons.Outlined.Link
    NewFeature.SHEET_METAL -> Icons.Outlined.Description
    NewFeature.SURFACE_EXTRUDE -> Icons.Outlined.Upload
    NewFeature.SURFACE_REVOLVE -> Icons.Outlined.Autorenew
    NewFeature.SURFACE_LOFT -> Icons.Outlined.Layers
    NewFeature.PATCH -> Icons.Outlined.FormatPaint
    NewFeature.SEW -> Icons.Outlined.ContentPaste
    NewFeature.THICKEN -> Icons.Outlined.LineWeight
}

val FeatureKind.icon: ImageVector get() = when (this) {
    is FeatureKind.Sketch -> Icons.Outlined.Draw
    is FeatureKind.Extrude -> NewFeature.EXTRUDE.icon
    is FeatureKind.Revolve -> NewFeature.REVOLVE.icon
    is FeatureKind.Sweep -> NewFeature.SWEEP.icon
    is FeatureKind.Loft -> NewFeature.LOFT.icon
    is FeatureKind.Fillet -> NewFeature.FILLET.icon
    is FeatureKind.Chamfer -> NewFeature.CHAMFER.icon
    is FeatureKind.Shell -> NewFeature.SHELL.icon
    is FeatureKind.Draft -> NewFeature.DRAFT.icon
    is FeatureKind.Rib -> NewFeature.RIB.icon
    is FeatureKind.Thread -> NewFeature.THREAD.icon
    is FeatureKind.Hole -> NewFeature.HOLE.icon
    is FeatureKind.Pattern -> NewFeature.PATTERN.icon
    is FeatureKind.Mirror -> NewFeature.MIRROR.icon
    is FeatureKind.PushPull -> NewFeature.PUSH_PULL.icon
    is FeatureKind.Primitive -> NewFeature.BOX.icon
    is FeatureKind.Combine -> NewFeature.COMBINE.icon
    is FeatureKind.Split -> NewFeature.SPLIT.icon
    is FeatureKind.Move -> NewFeature.MOVE.icon
    is FeatureKind.ImportStep -> Icons.Outlined.FileOpen
    is FeatureKind.Plane -> NewFeature.PLANE.icon
    is FeatureKind.Joint -> NewFeature.JOINT.icon
    is FeatureKind.SheetMetal -> NewFeature.SHEET_METAL.icon
    is FeatureKind.Surface -> NewFeature.SURFACE_EXTRUDE.icon
    is FeatureKind.Patch -> NewFeature.PATCH.icon
    is FeatureKind.Sew -> NewFeature.SEW.icon
    is FeatureKind.Thicken -> NewFeature.THICKEN.icon
}

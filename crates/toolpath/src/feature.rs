//! What each stretch of extrusion is for, from the slicer's comments.

/// The kinds of extrusion the preview colours. Bambu Studio, OrcaSlicer,
/// PrusaSlicer and Cura each name them differently; `from_comment` maps
/// their names onto these.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
#[repr(u8)]
pub enum Feature {
    OuterWall,
    InnerWall,
    Overhang,
    SparseInfill,
    SolidInfill,
    Top,
    Bottom,
    Bridge,
    Gap,
    Support,
    SupportInterface,
    SkirtBrim,
    PrimeTower,
    Ironing,
    Other,
}

impl Feature {
    pub const ALL: [Feature; 15] = [
        Feature::OuterWall,
        Feature::InnerWall,
        Feature::Overhang,
        Feature::SparseInfill,
        Feature::SolidInfill,
        Feature::Top,
        Feature::Bottom,
        Feature::Bridge,
        Feature::Gap,
        Feature::Support,
        Feature::SupportInterface,
        Feature::SkirtBrim,
        Feature::PrimeTower,
        Feature::Ironing,
        Feature::Other,
    ];

    pub fn name(self) -> &'static str {
        match self {
            Feature::OuterWall => "Outer wall",
            Feature::InnerWall => "Inner wall",
            Feature::Overhang => "Overhang wall",
            Feature::SparseInfill => "Sparse infill",
            Feature::SolidInfill => "Solid infill",
            Feature::Top => "Top surface",
            Feature::Bottom => "Bottom surface",
            Feature::Bridge => "Bridge",
            Feature::Gap => "Gap fill",
            Feature::Support => "Support",
            Feature::SupportInterface => "Support interface",
            Feature::SkirtBrim => "Skirt and brim",
            Feature::PrimeTower => "Prime tower",
            Feature::Ironing => "Ironing",
            Feature::Other => "Other",
        }
    }

    /// The colour the preview draws it in. Close to the slicers' own, so the
    /// view reads the same as the one the file was made in.
    pub fn rgb(self) -> [u8; 3] {
        match self {
            Feature::OuterWall => [0xE8, 0x74, 0x3B],
            Feature::InnerWall => [0xF2, 0xC1, 0x4E],
            Feature::Overhang => [0x3B, 0x82, 0xF6],
            Feature::SparseInfill => [0xB3, 0x3A, 0x3A],
            Feature::SolidInfill => [0xA0, 0x4C, 0xC2],
            Feature::Top => [0xF2, 0x8C, 0xA8],
            Feature::Bottom => [0x6F, 0x7B, 0xF7],
            Feature::Bridge => [0x4F, 0xB0, 0xC6],
            Feature::Gap => [0xF4, 0xF4, 0xF4],
            Feature::Support => [0x2F, 0xA3, 0x6B],
            Feature::SupportInterface => [0x7F, 0xD1, 0x8B],
            Feature::SkirtBrim => [0x1E, 0x9E, 0x9E],
            Feature::PrimeTower => [0x8E, 0x8E, 0x93],
            Feature::Ironing => [0xA2, 0x84, 0x5E],
            Feature::Other => [0x9A, 0xA0, 0xA6],
        }
    }

    /// Map a slicer's feature name (`; FEATURE: Outer wall`,
    /// `;TYPE:External perimeter`, `;TYPE:WALL-OUTER`). The order of the
    /// checks matters: "Top solid infill" is a top surface, not solid infill.
    pub fn from_comment(name: &str) -> Feature {
        let n = name.trim().to_ascii_lowercase();
        let has = |s: &str| n.contains(s);
        if has("ironing") {
            Feature::Ironing
        } else if has("prime tower") || has("wipe tower") || has("prime-tower") || has("prime_tower") {
            Feature::PrimeTower
        } else if has("skirt") || has("brim") {
            Feature::SkirtBrim
        } else if has("support") && has("interface") {
            Feature::SupportInterface
        } else if has("support") {
            Feature::Support
        } else if has("bridge") {
            Feature::Bridge
        } else if has("gap") {
            Feature::Gap
        } else if has("top") {
            Feature::Top
        } else if has("bottom") {
            Feature::Bottom
        } else if has("overhang") {
            Feature::Overhang
        } else if has("outer") || has("external") {
            Feature::OuterWall
        } else if has("solid") || has("skin") {
            Feature::SolidInfill
        } else if has("infill") || has("fill") {
            Feature::SparseInfill
        } else if has("inner") || has("perimeter") || has("wall") {
            Feature::InnerWall
        } else {
            Feature::Other
        }
    }
}

#[cfg(test)]
mod tests {
    use super::Feature::{self, *};

    #[test]
    fn slicer_names_map_to_features() {
        let cases = [
            // Bambu Studio / OrcaSlicer
            ("Outer wall", OuterWall),
            ("Inner wall", InnerWall),
            ("Overhang wall", Overhang),
            ("Sparse infill", SparseInfill),
            ("Internal solid infill", SolidInfill),
            ("Top surface", Top),
            ("Bottom surface", Bottom),
            ("Internal Bridge", Bridge),
            ("Gap infill", Gap),
            ("Support transition", Support),
            ("Support interface", SupportInterface),
            ("Brim", SkirtBrim),
            ("Prime tower", PrimeTower),
            ("Ironing", Ironing),
            ("Custom", Other),
            // PrusaSlicer
            ("External perimeter", OuterWall),
            ("Perimeter", InnerWall),
            ("Overhang perimeter", Overhang),
            ("Top solid infill", Top),
            ("Solid infill", SolidInfill),
            ("Internal infill", SparseInfill),
            ("Bridge infill", Bridge),
            ("Gap fill", Gap),
            ("Skirt/Brim", SkirtBrim),
            ("Support material interface", SupportInterface),
            ("Wipe tower", PrimeTower),
            // Cura
            ("WALL-OUTER", OuterWall),
            ("WALL-INNER", InnerWall),
            ("SKIN", SolidInfill),
            ("FILL", SparseInfill),
            ("SUPPORT-INTERFACE", SupportInterface),
            ("SKIRT", SkirtBrim),
            ("PRIME-TOWER", PrimeTower),
        ];
        for (name, want) in cases {
            assert_eq!(Feature::from_comment(name), want, "{name}");
        }
    }

    #[test]
    fn every_feature_has_its_own_colour() {
        let mut seen = std::collections::HashSet::new();
        for f in Feature::ALL {
            assert!(seen.insert(f.rgb()), "{f:?} shares a colour");
        }
    }
}

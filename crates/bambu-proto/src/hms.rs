//! Health Management System (HMS) codes and `print_error` values.

use serde_json::Value;

/// One entry of the printer's `hms` array.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct HmsCode {
    pub attr: u32,
    pub code: u32,
}

impl HmsCode {
    pub(crate) fn from_value(v: &Value) -> Option<Self> {
        let attr = crate::json::num(v, "attr")? as u32;
        let code = crate::json::num(v, "code")? as u32;
        Some(Self { attr, code })
    }

    /// `0300_0100_0001_0007` form, as used by Bambu's wiki and apps.
    pub fn id(&self) -> String {
        format!(
            "{:04X}_{:04X}_{:04X}_{:04X}",
            self.attr >> 16,
            self.attr & 0xFFFF,
            self.code >> 16,
            self.code & 0xFFFF
        )
    }

    pub fn severity(&self) -> Severity {
        match self.code >> 16 {
            1 => Severity::Fatal,
            2 => Severity::Serious,
            3 => Severity::Common,
            4 => Severity::Info,
            _ => Severity::Unknown,
        }
    }

    /// Bambu wiki page explaining the code.
    pub fn wiki_url(&self) -> String {
        format!(
            "https://wiki.bambulab.com/en/x1/troubleshooting/hmscode/{}",
            self.id()
        )
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Severity {
    Fatal,
    Serious,
    Common,
    Info,
    Unknown,
}

/// The `print_error` field: 0 means no error.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct PrintError(pub u32);

impl PrintError {
    /// `0300_400C` form.
    pub fn id(&self) -> String {
        format!("{:04X}_{:04X}", self.0 >> 16, self.0 & 0xFFFF)
    }

    /// The printer reports a cancelled job through `print_error` too; that
    /// isn't a fault and UIs usually hide it.
    pub fn is_cancellation(&self) -> bool {
        self.0 == 0x0300_400C
    }

    pub fn wiki_url(&self) -> String {
        format!(
            "https://wiki.bambulab.com/en/x1/troubleshooting/hmscode/{}",
            self.id()
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hms_formatting() {
        let h = HmsCode {
            attr: 0x0300_0100,
            code: 0x0001_0007,
        };
        assert_eq!(h.id(), "0300_0100_0001_0007");
        assert_eq!(h.severity(), Severity::Fatal);
        assert!(h.wiki_url().ends_with("/0300_0100_0001_0007"));
    }

    #[test]
    fn print_error_formatting() {
        let e = PrintError(0x0300_400C);
        assert_eq!(e.id(), "0300_400C");
        assert!(e.is_cancellation());
    }
}

//! Small dense linear algebra for the solver. Sketches have at most a few
//! hundred unknowns, so plain row-major matrices are fast enough and keep the
//! crate free of dependencies.

/// Row-major `rows × cols` matrix.
#[derive(Debug, Clone, PartialEq)]
pub struct Matrix {
    pub rows: usize,
    pub cols: usize,
    pub data: Vec<f64>,
}

impl Matrix {
    pub fn zeros(rows: usize, cols: usize) -> Self {
        Matrix {
            rows,
            cols,
            data: vec![0.0; rows * cols],
        }
    }

    #[inline]
    pub fn at(&self, r: usize, c: usize) -> f64 {
        self.data[r * self.cols + c]
    }

    #[inline]
    pub fn set(&mut self, r: usize, c: usize, v: f64) {
        self.data[r * self.cols + c] = v;
    }

    pub fn row(&self, r: usize) -> &[f64] {
        &self.data[r * self.cols..(r + 1) * self.cols]
    }
}

/// Solves `a x = b` for square `a` by Gaussian elimination with partial
/// pivoting. Returns `None` when `a` is singular.
pub fn solve_square(mut a: Matrix, mut b: Vec<f64>) -> Option<Vec<f64>> {
    let n = a.rows;
    debug_assert_eq!(a.cols, n);
    let scale = a.data.iter().fold(0.0f64, |m, v| m.max(v.abs())).max(1e-300);
    for k in 0..n {
        let (piv, best) = (k..n)
            .map(|r| (r, a.at(r, k).abs()))
            .fold((k, -1.0), |m, x| if x.1 > m.1 { x } else { m });
        if best <= scale * 1e-14 {
            return None;
        }
        if piv != k {
            for c in 0..n {
                a.data.swap(k * n + c, piv * n + c);
            }
            b.swap(k, piv);
        }
        let d = a.at(k, k);
        for r in k + 1..n {
            let f = a.at(r, k) / d;
            if f == 0.0 {
                continue;
            }
            for c in k..n {
                let v = a.at(r, c) - f * a.at(k, c);
                a.set(r, c, v);
            }
            b[r] -= f * b[k];
        }
    }
    let mut x = vec![0.0; n];
    for k in (0..n).rev() {
        let mut s = b[k];
        for (c, xc) in x.iter().enumerate().skip(k + 1) {
            s -= a.at(k, c) * xc;
        }
        x[k] = s / a.at(k, k);
    }
    Some(x)
}

/// Reduced row echelon form with full pivot search per column. Returns the
/// pivot columns and, for each kept row, which input row it came from. Rows
/// that reduce to zero (dependent on earlier rows, in input order) are the
/// redundant ones.
pub struct Echelon {
    pub rank: usize,
    /// Pivot column of each independent row.
    pub pivots: Vec<usize>,
    /// Input rows that added nothing new, in order.
    pub dependent_rows: Vec<usize>,
    /// The reduced independent rows (each `cols` long), pivot entry 1.
    pub basis: Vec<Vec<f64>>,
}

/// Incremental elimination in row order: a row that the earlier rows already
/// span is reported as dependent. `tol` is relative to the row's own size.
pub fn echelon(m: &Matrix, tol: f64) -> Echelon {
    let mut basis: Vec<Vec<f64>> = Vec::new();
    let mut pivots: Vec<usize> = Vec::new();
    let mut dependent_rows = Vec::new();
    for r in 0..m.rows {
        let mut row = m.row(r).to_vec();
        let norm = row.iter().fold(0.0f64, |a, v| a.max(v.abs()));
        if norm == 0.0 {
            dependent_rows.push(r);
            continue;
        }
        for (b, &p) in basis.iter().zip(&pivots) {
            let f = row[p];
            if f != 0.0 {
                for (x, y) in row.iter_mut().zip(b) {
                    *x -= f * y;
                }
            }
        }
        let (pc, pv) = row
            .iter()
            .enumerate()
            .fold((0, 0.0f64), |m, (i, v)| if v.abs() > m.1.abs() { (i, *v) } else { m });
        if pv.abs() <= tol * norm {
            dependent_rows.push(r);
            continue;
        }
        for x in row.iter_mut() {
            *x /= pv;
        }
        // Keep the basis fully reduced so later pivots stay independent.
        for b in basis.iter_mut() {
            let f = b[pc];
            if f != 0.0 {
                for (x, y) in b.iter_mut().zip(&row) {
                    *x -= f * y;
                }
            }
        }
        basis.push(row);
        pivots.push(pc);
    }
    Echelon {
        rank: basis.len(),
        pivots,
        dependent_rows,
        basis,
    }
}

impl Echelon {
    /// For each column: whether it is fixed by the rows, i.e. every vector of
    /// the null space is zero there. A free column (not a pivot) is never
    /// fixed; a pivot column is fixed when its row has nothing in the free
    /// columns.
    pub fn determined(&self, cols: usize, tol: f64) -> Vec<bool> {
        let mut is_pivot = vec![false; cols];
        for &p in &self.pivots {
            is_pivot[p] = true;
        }
        let mut out = vec![false; cols];
        for (row, &p) in self.basis.iter().zip(&self.pivots) {
            out[p] = row.iter().enumerate().all(|(c, v)| is_pivot[c] || v.abs() <= tol);
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn solves_and_ranks() {
        let mut a = Matrix::zeros(2, 2);
        a.data = vec![2.0, 1.0, 1.0, 3.0];
        let x = solve_square(a, vec![3.0, 5.0]).unwrap();
        assert!((x[0] - 0.8).abs() < 1e-12 && (x[1] - 1.4).abs() < 1e-12);

        let mut m = Matrix::zeros(3, 3);
        m.data = vec![1.0, 0.0, 0.0, 2.0, 0.0, 0.0, 0.0, 1.0, 1.0];
        let e = echelon(&m, 1e-10);
        assert_eq!(e.rank, 2);
        assert_eq!(e.dependent_rows, vec![1]);
        assert_eq!(e.determined(3, 1e-10), vec![true, false, false]);
    }
}

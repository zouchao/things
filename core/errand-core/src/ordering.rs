//! 分数排序（design.md §3）：每一行有一个实数排序值，拖动或键盘挪动只在相邻两行之间插值，
//! 不整表重编号。两个邻居之间挤不下 n 行（每段 ≤ `MIN_GAP`），或者邻居还没排过（值是 NULL）时，
//! 先把当前列表重排成 `1..=len`，再插值。
//!
//! 任务列表（`ops::place`，排序值可能是 NULL）和清单、分组标题、侧边栏
//! （`organize::slot_values`，排序值 NOT NULL）共用这一套算术：邻居选择、重排判定、插值。
//! 落库由调用方给一个 `write` 闭包，所以两边各写自己的表和列，算术只有一份。

use crate::ops::conflict;
use crate::CoreError;

/// 排序值的最小间隔：插值比这更密时重排当前列表（design.md §3）。
pub(crate) const MIN_GAP: f64 = 1e-6;

/// 一行在内存里的排序值：`f64` 是 NOT NULL 的列（清单、分组标题、领域），
/// `Option<f64>` 是可能还没排过的列（任务列表的 `sort_order`、`today_order`）。
pub(crate) trait OrderValue {
    /// 当前值；`None` 表示这一行还没排过。
    fn order(&self) -> Option<f64>;
    fn set_order(&mut self, value: f64);
}

impl OrderValue for f64 {
    fn order(&self) -> Option<f64> {
        Some(*self)
    }
    fn set_order(&mut self, value: f64) {
        *self = value;
    }
}

impl OrderValue for Option<f64> {
    fn order(&self) -> Option<f64> {
        *self
    }
    fn set_order(&mut self, value: f64) {
        *self = Some(value);
    }
}

/// 在 `rest`（不含被移动的行）里 `after` 与 `before` 之间给 `n` 行取排序值。
/// 两个邻居都不传表示放到末尾；邻居不在列表里或不相邻说明界面的视图已过期，返回冲突。
/// 需要重排时先按显示顺序把 `rest` 每一行写成 `1..=len`（`write` 落库），再插值。
pub(crate) fn slot_values<V: OrderValue>(
    rest: &mut [(String, V)],
    after: Option<&str>,
    before: Option<&str>,
    n: usize,
    mut write: impl FnMut(&str, f64) -> Result<(), CoreError>,
) -> Result<Vec<f64>, CoreError> {
    let (lo, hi) = neighbours(rest, after, before)?;
    let n_f = n as f64;
    // 邻居还没排过（NULL），或者两个邻居之间挤不下 n 行：先重排当前列表，保持显示顺序。
    let unordered = lo.is_some_and(|i| rest[i].1.order().is_none())
        || hi.is_some_and(|j| rest[j].1.order().is_none());
    let gap_ok = !unordered
        && match (at(rest, lo), at(rest, hi)) {
            (Some(l), Some(h)) => (h - l) / (n_f + 1.0) > MIN_GAP,
            _ => true,
        };
    if !gap_ok {
        for (k, (id, slot)) in rest.iter_mut().enumerate() {
            let v = (k + 1) as f64;
            write(id, v)?;
            slot.set_order(v);
        }
    }
    let (start, step) = match (at(rest, lo), at(rest, hi)) {
        (Some(l), Some(h)) => (l, (h - l) / (n_f + 1.0)),
        (Some(l), None) => (l, 1.0),
        (None, Some(h)) => (h - n_f - 1.0, 1.0),
        (None, None) => (0.0, 1.0),
    };
    Ok((1..=n).map(|k| start + step * k as f64).collect())
}

/// 相邻两行在 `rest` 里的下标：`None` 表示列表的这一端。
fn neighbours<T>(
    rest: &[(String, T)],
    after: Option<&str>,
    before: Option<&str>,
) -> Result<(Option<usize>, Option<usize>), CoreError> {
    let pos = |id: &str| rest.iter().position(|(x, _)| x == id);
    Ok(match (after, before) {
        (None, None) => (rest.len().checked_sub(1), None),
        (Some(a), None) => {
            let i = pos(a).ok_or_else(|| conflict(a))?;
            (Some(i), (i + 1 < rest.len()).then_some(i + 1))
        }
        (None, Some(b)) => {
            let j = pos(b).ok_or_else(|| conflict(b))?;
            (j.checked_sub(1), Some(j))
        }
        (Some(a), Some(b)) => {
            let i = pos(a).ok_or_else(|| conflict(a))?;
            let j = pos(b).ok_or_else(|| conflict(b))?;
            if j != i + 1 {
                return Err(conflict(b));
            }
            (Some(i), Some(j))
        }
    })
}

/// 第 `i` 行的排序值；`i` 为 `None`（列表的这一端）或那一行还没排过时都是 `None`。
fn at<V: OrderValue>(rest: &[(String, V)], i: Option<usize>) -> Option<f64> {
    i.and_then(|i| rest[i].1.order())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ErrorCode;

    fn rows(values: &[(&str, f64)]) -> Vec<(String, f64)> {
        values
            .iter()
            .map(|(id, v)| ((*id).to_owned(), *v))
            .collect()
    }

    fn maybe(values: &[(&str, Option<f64>)]) -> Vec<(String, Option<f64>)> {
        values
            .iter()
            .map(|(id, v)| ((*id).to_owned(), *v))
            .collect()
    }

    /// 取到的值、重排写过的行（顺序就是写的顺序）、`rest` 最后的值。
    type Placed = (
        Result<Vec<f64>, CoreError>,
        Vec<(String, f64)>,
        Vec<Option<f64>>,
    );

    /// 取一次排序值，同时记下重排写了哪些行和 `rest` 最后的值。
    fn place<V: OrderValue>(
        mut rest: Vec<(String, V)>,
        after: Option<&str>,
        before: Option<&str>,
        n: usize,
    ) -> Placed {
        let mut writes = Vec::new();
        let values = slot_values(&mut rest, after, before, n, |id, v| {
            writes.push((id.to_owned(), v));
            Ok(())
        });
        let left = rest.iter().map(|(_, s)| s.order()).collect();
        (values, writes, left)
    }

    #[test]
    fn an_empty_list_starts_at_one() {
        let (v, w, _) = place(Vec::<(String, f64)>::new(), None, None, 1);
        assert_eq!(v.unwrap(), vec![1.0]);
        assert!(w.is_empty());
        let (v, _, _) = place(Vec::<(String, f64)>::new(), None, None, 3);
        assert_eq!(v.unwrap(), vec![1.0, 2.0, 3.0]);
    }

    #[test]
    fn no_neighbours_appends_after_the_last_row() {
        let rest = rows(&[("a", 1.0), ("b", 2.0), ("c", 5.0)]);
        let (v, w, _) = place(rest.clone(), None, None, 1);
        assert_eq!(v.unwrap(), vec![6.0]);
        assert!(w.is_empty(), "间隔够宽就不重排");
        let (v, _, _) = place(rest, None, None, 3);
        assert_eq!(v.unwrap(), vec![6.0, 7.0, 8.0]);
    }

    #[test]
    fn before_the_first_row_leaves_room_for_every_moved_row() {
        let rest = rows(&[("a", 10.0), ("b", 20.0)]);
        let (v, w, _) = place(rest.clone(), None, Some("a"), 1);
        assert_eq!(v.unwrap(), vec![9.0]);
        assert!(w.is_empty());
        let (v, _, _) = place(rest, None, Some("a"), 3);
        assert_eq!(v.unwrap(), vec![7.0, 8.0, 9.0], "n 行都排在 a 前面");
    }

    #[test]
    fn between_neighbours_splits_the_gap_evenly() {
        let rest = rows(&[("a", 1.0), ("b", 2.0)]);
        let (v, w, _) = place(rest.clone(), Some("a"), Some("b"), 1);
        assert_eq!(v.unwrap(), vec![1.5]);
        assert!(w.is_empty());
        let (v, _, _) = place(rest, Some("a"), Some("b"), 3);
        assert_eq!(v.unwrap(), vec![1.25, 1.5, 1.75], "分成 n + 1 段");
    }

    #[test]
    fn after_the_last_row_steps_by_one() {
        let rest = rows(&[("a", 1.0), ("b", 2.0)]);
        let (v, w, _) = place(rest.clone(), Some("b"), None, 1);
        assert_eq!(v.unwrap(), vec![3.0]);
        assert!(w.is_empty());
        let (v, _, _) = place(rest, Some("b"), None, 2);
        assert_eq!(v.unwrap(), vec![3.0, 4.0]);
    }

    /// 判定是「比 MIN_GAP 宽才够」：正好等于 MIN_GAP 也要重排，而且是整个列表，不只是邻居两行。
    #[test]
    fn a_gap_exactly_at_the_minimum_renumbers_the_whole_list_first() {
        let rest = rows(&[("a", 0.0), ("b", 2.0 * MIN_GAP), ("c", 100.0)]);
        let (v, w, left) = place(rest, Some("a"), Some("b"), 1);
        assert_eq!(
            w,
            rows(&[("a", 1.0), ("b", 2.0), ("c", 3.0)]),
            "整个列表按显示顺序重排，写的顺序也是显示顺序"
        );
        assert_eq!(left, vec![Some(1.0), Some(2.0), Some(3.0)]);
        assert_eq!(v.unwrap(), vec![1.5], "重排之后再插值");
    }

    /// 比 MIN_GAP 宽一个浮点单位就照常插值：边界两边都钉住。
    #[test]
    fn a_gap_just_above_the_minimum_interpolates() {
        let wider = f64::from_bits(MIN_GAP.to_bits() + 1);
        let rest = rows(&[("a", 0.0), ("b", 2.0 * wider)]);
        let (v, w, left) = place(rest, Some("a"), Some("b"), 1);
        assert!(w.is_empty());
        assert_eq!(v.unwrap(), vec![wider]);
        assert_eq!(left, vec![Some(0.0), Some(2.0 * wider)]);
    }

    #[test]
    fn a_tiny_gap_renumbers_instead_of_losing_precision() {
        let rest = rows(&[("a", 1.0), ("b", 1.0 + 1e-9)]);
        let (v, w, _) = place(rest, Some("a"), Some("b"), 1);
        assert_eq!(w, rows(&[("a", 1.0), ("b", 2.0)]));
        assert_eq!(v.unwrap(), vec![1.5]);
    }

    /// 邻居还没排过（任务列表里 `sort_order` 是 NULL）：先重排，不能拿「没有值」当列表端点插值。
    #[test]
    fn a_neighbour_that_was_never_ordered_renumbers_the_list() {
        let rest = maybe(&[("a", Some(1.0)), ("b", None), ("c", Some(1000.0))]);
        let (v, w, left) = place(rest, Some("a"), Some("b"), 1);
        assert_eq!(w, rows(&[("a", 1.0), ("b", 2.0), ("c", 3.0)]));
        assert_eq!(left, vec![Some(1.0), Some(2.0), Some(3.0)]);
        assert_eq!(v.unwrap(), vec![1.5]);
    }

    /// 没排过的那一行在列表开头（上面没有邻居）时一样要重排。
    #[test]
    fn a_null_neighbour_at_the_top_renumbers_too() {
        let rest = maybe(&[("a", None), ("b", Some(5.0))]);
        let (v, w, _) = place(rest, None, Some("a"), 1);
        assert_eq!(w, rows(&[("a", 1.0), ("b", 2.0)]));
        assert_eq!(v.unwrap(), vec![0.0], "重排后 a 是 1，插到它前面就是 0");
    }

    /// 放到末尾，可是最后一行还没排过。
    #[test]
    fn appending_after_a_row_that_was_never_ordered_renumbers() {
        let rest = maybe(&[("a", Some(2.0)), ("b", None)]);
        let (v, w, _) = place(rest, None, None, 1);
        assert_eq!(w, rows(&[("a", 1.0), ("b", 2.0)]));
        assert_eq!(v.unwrap(), vec![3.0]);
    }

    /// 一次挪多行：n 行把间隔分成 n + 1 段，严格递增、都落在两个邻居之间。
    #[test]
    fn many_rows_share_one_gap() {
        let rest = rows(&[("a", 1.0), ("b", 2.0)]);
        let (v, w, _) = place(rest, Some("a"), Some("b"), 5);
        let v = v.unwrap();
        assert!(w.is_empty());
        assert_eq!(v.len(), 5);
        assert!(v.first().unwrap() > &1.0 && v.last().unwrap() < &2.0);
        assert!(v.windows(2).all(|p| p[0] < p[1]));
        let step = (2.0 - 1.0) / 6.0;
        assert!(v.windows(2).all(|p| (p[1] - p[0] - step).abs() < 1e-12));
    }

    /// 两种列（NOT NULL 的 `f64` 和可空的 `Option<f64>`）走同一套算术，值和写入一模一样。
    #[test]
    fn both_column_kinds_take_the_same_values() {
        for (after, before, n) in [
            (None, None, 1),
            (None, None, 3),
            (Some("a"), None, 2),
            (None, Some("a"), 2),
            (Some("a"), Some("b"), 1),
            (Some("a"), Some("b"), 3),
            (Some("b"), Some("c"), 2),
        ] {
            let plain = rows(&[("a", 0.0), ("b", 3.0), ("c", 9.0)]);
            let nullable = maybe(&[("a", Some(0.0)), ("b", Some(3.0)), ("c", Some(9.0))]);
            let (p, pw, pr) = place(plain, after, before, n);
            let (q, qw, qr) = place(nullable, after, before, n);
            assert_eq!(p.unwrap(), q.unwrap(), "{after:?} {before:?} n={n}");
            assert_eq!(pw, qw);
            assert_eq!(pr, qr);
        }
    }

    /// 界面的视图过期：邻居不在列表里、或两个邻居不相邻，都是冲突，一行也不写。
    #[test]
    fn stale_neighbours_are_a_conflict_and_nothing_is_written() {
        for (after, before, id) in [
            (Some("gone"), None, "gone"),
            (None, Some("gone"), "gone"),
            (Some("a"), Some("c"), "c"), // 中间还有 b
            (Some("b"), Some("a"), "a"), // 上下颠倒
            (Some("a"), Some("a"), "a"), // 同一个邻居
        ] {
            let rest = rows(&[("a", 1.0), ("b", 2.0), ("c", 3.0)]);
            let (v, w, _) = place(rest, after, before, 1);
            assert!(
                matches!(v, Err(CoreError::Conflict { id: ref got }) if got == id),
                "{after:?} {before:?}: {v:?}"
            );
            assert!(w.is_empty());
        }
    }

    /// 落库失败就停下、把错误交回去（整条命令回滚）。
    #[test]
    fn a_failed_write_stops_the_renumbering() {
        let mut rest = rows(&[("a", 0.0), ("b", 2.0 * MIN_GAP), ("c", 100.0)]);
        let mut written = Vec::new();
        let err = slot_values(&mut rest, Some("a"), Some("b"), 1, |id, v| {
            written.push((id.to_owned(), v));
            if id == "b" {
                return Err(CoreError::Invalid {
                    reason: "disk full".into(),
                });
            }
            Ok(())
        })
        .unwrap_err();
        assert_eq!(err.code(), ErrorCode::InvalidArgument);
        assert_eq!(written, rows(&[("a", 1.0), ("b", 2.0)]));
    }
}

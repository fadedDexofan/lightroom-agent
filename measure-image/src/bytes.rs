#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Order {
    Big,
    Little,
}

pub(crate) fn slice(bytes: &[u8], at: usize, length: usize) -> Option<&[u8]> {
    bytes.get(at..at.checked_add(length)?)
}

fn array<const N: usize>(bytes: &[u8], at: usize) -> Option<[u8; N]> {
    slice(bytes, at, N)?.try_into().ok()
}

pub(crate) fn u16_at(bytes: &[u8], at: usize, order: Order) -> Option<u16> {
    array(bytes, at).map(match order {
        Order::Big => u16::from_be_bytes,
        Order::Little => u16::from_le_bytes,
    })
}

pub(crate) fn u32_at(bytes: &[u8], at: usize, order: Order) -> Option<u32> {
    array(bytes, at).map(match order {
        Order::Big => u32::from_be_bytes,
        Order::Little => u32::from_le_bytes,
    })
}

pub(crate) fn be_u16(bytes: &[u8], at: usize) -> Option<u16> {
    u16_at(bytes, at, Order::Big)
}

pub(crate) fn be_u32(bytes: &[u8], at: usize) -> Option<u32> {
    u32_at(bytes, at, Order::Big)
}

pub(crate) fn be_i32(bytes: &[u8], at: usize) -> Option<i32> {
    array(bytes, at).map(i32::from_be_bytes)
}

pub(crate) fn offset(value: u32) -> Option<usize> {
    usize::try_from(value).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn refuses_reads_whose_offset_overflows() {
        let bytes = [0u8; 8];
        for at in [usize::MAX, usize::MAX - 1, usize::MAX - 3] {
            assert_eq!(
                (
                    be_u16(&bytes, at),
                    u32_at(&bytes, at, Order::Little),
                    be_i32(&bytes, at),
                    slice(&bytes, at, 2),
                ),
                (None, None, None, None),
                "{at}"
            );
        }
    }
}

//! KeePass files that are damaged, as found by fuzzing. Invented data.
use vault_convert::{Error, keepass};
use vault_model::VaultId;

#[test]
fn a_damaged_file_is_refused_not_a_crash() {
    // A KDBX 3 header with an empty field that should have a number in it.
    let file = [
        3, 217, 162, 154, 103, 251, 75, 181, 1, 0, 3, 0, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 247, 87,
        58, 139, 20, 176, 167, 166, 48, 33, 40, 131, 77, 236, 137, 238, 225, 171, 63, 169, 17, 15,
        177, 208, 122,
    ];
    let r = keepass::read(&file, "x", None, VaultId([7; 16]));
    assert!(matches!(r, Err(Error::Unreadable(_))));
}

use matfile::MatFile;
use std::fs::File;

fn main() {
    let path = std::env::args()
        .nth(1)
        .or_else(|| std::env::var("CCS_TEST_DATA").ok().map(|d| format!("{d}/sample.set")))
        .expect("Pass a .set/.mat path as arg 1 or set CCS_TEST_DATA");
    let file = File::open(&path).unwrap();
    let mat = MatFile::parse(file).unwrap();

    for array in mat.arrays() {
        println!("Name: {}", array.name());
    }
}

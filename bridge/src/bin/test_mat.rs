use matfile::MatFile;
use std::fs::File;

fn main() {
    let file = File::open(
        "/data/example/COHORT014_SESSION1.set",
    )
    .unwrap();
    let mat = MatFile::parse(file).unwrap();

    for array in mat.arrays() {
        println!("Name: {}", array.name());
    }
}

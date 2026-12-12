// SPDX-License-Identifier: MPL-2.0
// Inspect the saved file out of process using paint.type's reference decoder.
fn main() {
    let path = std::env::args().nth(1).expect("expected a .ptype drawing");
    let canvas = ptype_format::decode_from_file(&path).expect("invalid .ptype drawing");
    assert_eq!((canvas.width, canvas.height), (1024, 768));
    assert_eq!(canvas.format, ptype_format::FORMAT_RGBA16F);
    assert_eq!(canvas.layers.len(), 2);
    assert_eq!(canvas.layers[0].name, "Layer 1");
    let painted = &canvas.layers[1];
    assert_eq!(painted.name, "Layer 2");

    // Positive finite binary16 samples have bit patterns 1 through 0x7bff.
    let positive = 1..=0x7bff;
    let red_pixels = painted
        .tiles
        .values()
        .flat_map(|tile| tile.pixels.chunks_exact(4))
        .filter(|p| positive.contains(&p[0]) && p[1] == 0 && p[2] == 0 && positive.contains(&p[3]))
        .count();
    assert!(red_pixels > 0, "saved layer has no visible red stroke");
    println!(
        "Layer 2: {} tiles, {red_pixels} painted red pixels",
        painted.tiles.len()
    );
}

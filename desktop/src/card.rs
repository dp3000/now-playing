use crate::history::Recap;
use ab_glyph::{Font, FontRef, ScaleFont, point};
use image::{Rgb, RgbImage};

const PEACH: [u8; 3] = [255, 194, 154];
const WHITE: [u8; 3] = [255, 249, 245];

fn line(image: &mut RgbImage, y: f32, size: f32, content: &str, color: [u8; 3]) {
    let font = FontRef::try_from_slice(epaint_default_fonts::UBUNTU_LIGHT).unwrap();
    let glyphs = font.as_scaled(size);
    let mut x = 76.0;
    for c in content.chars() {
        let mut glyph = glyphs.scaled_glyph(c);
        let overflow = x + glyphs.h_advance(glyph.id) > 950.0;
        if overflow {
            glyph = glyphs.scaled_glyph('…');
        }
        glyph.position = point(x, y);
        x += glyphs.h_advance(glyph.id);
        if let Some(shape) = font.outline_glyph(glyph) {
            let origin = shape.px_bounds().min;
            shape.draw(|dx, dy, alpha| {
                if let Some(pixel) =
                    image.get_pixel_mut_checked(origin.x as u32 + dx, origin.y as u32 + dy)
                {
                    for (value, target) in pixel.0.iter_mut().zip(color) {
                        *value = (*value as f32 * (1.0 - alpha) + target as f32 * alpha) as u8;
                    }
                }
            });
        }
        if overflow {
            break;
        }
    }
}

pub fn render(recap: &Recap) -> RgbImage {
    let mut img = RgbImage::from_fn(1080, 1080, |x, y| {
        let t = ((x + y) as f32 / 2160.0).powi(2);
        Rgb([
            (45. + t * 122.) as u8,
            (18. + t * 35.) as u8,
            (57. + t * 35.) as u8,
        ])
    });
    line(&mut img, 116., 45., "N O W   P L A Y I N G", PEACH);
    line(&mut img, 236., 72., &recap.period, WHITE);
    line(&mut img, 420., 196., &recap.duration, WHITE);
    let plural = |n| if n == 1 { "" } else { "s" };
    line(
        &mut img,
        498.,
        56.,
        &format!(
            "{} play{}  /  {} artist{}",
            recap.plays,
            plural(recap.plays),
            recap.artists,
            plural(recap.artists)
        ),
        WHITE,
    );
    for i in 0..47 {
        let h = (20. + 75. * (0.31 * i as f32).sin().powi(2) * (0.8 * i as f32).cos().abs()) as u32;
        for x in 76 + i * 20..88 + i * 20 {
            for y in 688 - h..688 + h {
                img.put_pixel(x, y, Rgb([255, (118 + i * 2) as u8, (164 - i) as u8]));
            }
        }
    }
    line(&mut img, 896., 44., "TOP ARTIST", PEACH);
    let has_glyphs = FontRef::try_from_slice(epaint_default_fonts::UBUNTU_LIGHT).unwrap();
    if recap.top.chars().all(|c| has_glyphs.glyph_id(c).0 != 0) {
        line(&mut img, 995., 90., &recap.top, WHITE);
    } else {
        line(&mut img, 995., 72., "Name unavailable", WHITE);
    }
    img
}

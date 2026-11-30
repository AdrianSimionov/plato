use crate::device::CURRENT_DEVICE;
use crate::font::{Font, Fonts, font_from_style, STATS_STYLE, STATS_HEADER_STYLE};
use crate::framebuffer::Framebuffer;
use crate::geom::{Rectangle, CornerSpec, BorderSpec};
use crate::color::{BLACK, WHITE, TEXT_NORMAL, SEPARATOR_STRONG};
use crate::unit::scale_by_dpi;
use crate::view::{View, Event, Hub, Bus, Id, ID_FEEDER, RenderQueue, ViewId};
use crate::view::{BORDER_RADIUS_MEDIUM, THICKNESS_LARGE};
use crate::gesture::GestureEvent;
use crate::context::Context;

pub enum StatsLine {
    Header(String),
    Item(String),
    Separator,
}

pub struct StatsPanel {
    id: Id,
    rect: Rectangle,
    children: Vec<Box<dyn View>>,
    left: Vec<StatsLine>,
    right: Vec<StatsLine>,
    view_id: ViewId,
}

impl StatsPanel {
    pub fn new(rect: Rectangle, left: Vec<StatsLine>, right: Vec<StatsLine>) -> StatsPanel {
        StatsPanel {
            id: ID_FEEDER.next(),
            rect,
            children: Vec::new(),
            left,
            right,
            view_id: ViewId::ReadingStatsMenu,
        }
    }

    fn draw_column(&self, fb: &mut dyn Framebuffer, fonts: &mut Fonts, lines: &[StatsLine],
                   x: i32, width: i32, top: i32, row_height: i32, baseline_offset: i32, max_lines: usize) {
        let dpi = CURRENT_DEVICE.dpi;
        let mut splits = Vec::with_capacity(lines.len());
        let mut total_rows = 0;

        for line in lines {
            let split = match line {
                StatsLine::Separator => None,
                StatsLine::Header(text) => {
                    let font = font_from_style(fonts, &STATS_HEADER_STYLE, dpi);
                    split_to_width(font, text, width)
                },
                StatsLine::Item(text) => {
                    let font = font_from_style(fonts, &STATS_STYLE, dpi);
                    split_to_width(font, text, width)
                },
            };
            total_rows += if split.is_some() { 2 } else { 1 };
            splits.push(split);
        }

        let truncated = total_rows > max_lines && max_lines > 0;
        let available = if truncated { max_lines - 1 } else { max_lines };
        let mut y = top;
        let mut used = 0;

        for (i, line) in lines.iter().enumerate() {
            let split = splits[i];
            let rows = if split.is_some() { 2 } else { 1 };
            if used + rows > available {
                break;
            }

            match line {
                StatsLine::Separator => {
                    let sep_y = y + row_height / 2;
                    fb.draw_rectangle(&rect![x, sep_y, x + width, sep_y + 1], SEPARATOR_STRONG);
                },
                StatsLine::Header(text) => {
                    let font = font_from_style(fonts, &STATS_HEADER_STYLE, dpi);
                    draw_text(font, fb, text, split, x, width, y, row_height, baseline_offset);
                },
                StatsLine::Item(text) => {
                    let font = font_from_style(fonts, &STATS_STYLE, dpi);
                    draw_text(font, fb, text, split, x, width, y, row_height, baseline_offset);
                },
            }

            used += rows;
            y += rows as i32 * row_height;
        }

        if truncated && used < max_lines {
            let font = font_from_style(fonts, &STATS_STYLE, dpi);
            let plan = font.plan("…", Some(width), None);
            font.render(fb, TEXT_NORMAL[1], &plan, pt!(x, y + baseline_offset));
        }
    }
}

fn floor_char_boundary(text: &str, mut index: usize) -> usize {
    if index >= text.len() {
        return text.len();
    }
    while index > 0 && !text.is_char_boundary(index) {
        index -= 1;
    }
    index
}

// Return the byte offset where `text` should wrap to a right-aligned second
// line, or None if it already fits on one line.
fn split_to_width(font: &mut Font, text: &str, width: i32) -> Option<usize> {
    if font.plan(text, None, None).width <= width {
        return None;
    }

    let mut boundaries: Vec<usize> = text.char_indices().map(|(i, _)| i).collect();
    boundaries.push(text.len());

    let mut lo = 0;
    let mut hi = boundaries.len() - 1;
    while lo < hi {
        let mid = (lo + hi + 1) / 2;
        let boundary = floor_char_boundary(text, boundaries[mid]);
        if font.plan(&text[..boundary], None, None).width <= width {
            lo = mid;
        } else {
            hi = mid - 1;
        }
    }

    let mut split = boundaries[lo];
    if split == 0 {
        return None;
    }

    if let Some(space) = text[..split].rfind(char::is_whitespace) {
        if space > 0 {
            split = space;
        }
    }

    if text[split..].trim_start().is_empty() {
        None
    } else {
        Some(split)
    }
}

fn draw_text(font: &mut Font, fb: &mut dyn Framebuffer, text: &str, split: Option<usize>,
             x: i32, width: i32, y: i32, row_height: i32, baseline_offset: i32) {
    match split {
        Some(index) => {
            let (first, rest) = text.split_at(index);
            let first = first.trim_end();
            let rest = rest.trim_start();

            if !first.is_empty() {
                let plan = font.plan(first, None, None);
                font.render(fb, TEXT_NORMAL[1], &plan, pt!(x, y + baseline_offset));
            }

            if !rest.is_empty() {
                let plan = font.plan(rest, Some(width), None);
                font.render(fb, TEXT_NORMAL[1], &plan,
                            pt!(x + width - plan.width, y + row_height + baseline_offset));
            }
        },
        None => {
            let plan = font.plan(text, None, None);
            font.render(fb, TEXT_NORMAL[1], &plan, pt!(x, y + baseline_offset));
        },
    }
}

impl View for StatsPanel {
    fn handle_event(&mut self, evt: &Event, _hub: &Hub, bus: &mut Bus, _rq: &mut RenderQueue, _context: &mut Context) -> bool {
        match *evt {
            Event::Gesture(GestureEvent::Tap(_)) |
            Event::Gesture(GestureEvent::HoldFingerShort(..)) => {
                bus.push_back(Event::Close(self.view_id));
                true
            },
            Event::Gesture(..) => true,
            _ => false,
        }
    }

    fn render(&self, fb: &mut dyn Framebuffer, _rect: Rectangle, fonts: &mut Fonts) {
        let dpi = CURRENT_DEVICE.dpi;
        let border_radius = scale_by_dpi(BORDER_RADIUS_MEDIUM, dpi) as i32;
        let border_thickness = scale_by_dpi(THICKNESS_LARGE, dpi) as u16;

        fb.draw_rounded_rectangle_with_border(&self.rect,
                                              &CornerSpec::North(border_radius),
                                              &BorderSpec { thickness: border_thickness,
                                                            color: BLACK },
                                              &WHITE);

        let bt = border_thickness as i32;
        fb.draw_rectangle(&rect![self.rect.min.x + bt, self.rect.max.y - bt,
                                 self.rect.max.x - bt, self.rect.max.y],
                          WHITE);

        let (ascender, descender, line_height, em) = {
            let font = font_from_style(fonts, &STATS_STYLE, dpi);
            (font.ascender(), font.descender(), font.line_height(), font.em() as i32)
        };

        let padding = em;
        let column_gap = em + em / 2;
        let glyph_height = ascender - descender;
        let row_height = line_height;
        let baseline_offset = (row_height - glyph_height) / 2 + ascender;
        let column_space = self.rect.width() as i32 - 2 * padding - column_gap;
        let left_width = column_space * 2 / 5;
        let right_width = column_space - left_width;
        let top = self.rect.min.y + padding;
        let max_lines = ((self.rect.height() as i32 - 2 * padding) / row_height).max(1) as usize;

        let left_x = self.rect.min.x + padding;
        let right_x = left_x + left_width + column_gap;

        self.draw_column(fb, fonts, &self.left, left_x, left_width, top, row_height, baseline_offset, max_lines);
        self.draw_column(fb, fonts, &self.right, right_x, right_width, top, row_height, baseline_offset, max_lines);
    }

    fn is_background(&self) -> bool {
        true
    }

    fn rect(&self) -> &Rectangle {
        &self.rect
    }

    fn rect_mut(&mut self) -> &mut Rectangle {
        &mut self.rect
    }

    fn children(&self) -> &Vec<Box<dyn View>> {
        &self.children
    }

    fn children_mut(&mut self) -> &mut Vec<Box<dyn View>> {
        &mut self.children
    }

    fn id(&self) -> Id {
        self.id
    }

    fn view_id(&self) -> Option<ViewId> {
        Some(self.view_id)
    }
}

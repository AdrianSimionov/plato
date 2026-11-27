use crate::device::CURRENT_DEVICE;
use crate::font::{Fonts, font_from_style, STATS_STYLE, STATS_HEADER_STYLE};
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
        let truncated = lines.len() > max_lines && max_lines > 0;
        let visible = if truncated { max_lines - 1 } else { lines.len() };

        let mut y = top;
        for line in lines.iter().take(visible) {
            match line {
                StatsLine::Separator => {
                    let sep_y = y + row_height / 2;
                    fb.draw_rectangle(&rect![x, sep_y, x + width, sep_y + 1], SEPARATOR_STRONG);
                },
                StatsLine::Header(text) => {
                    let font = font_from_style(fonts, &STATS_HEADER_STYLE, dpi);
                    let plan = font.plan(text, Some(width), None);
                    font.render(fb, TEXT_NORMAL[1], &plan, pt!(x, y + baseline_offset));
                },
                StatsLine::Item(text) => {
                    let font = font_from_style(fonts, &STATS_STYLE, dpi);
                    let plan = font.plan(text, Some(width), None);
                    font.render(fb, TEXT_NORMAL[1], &plan, pt!(x, y + baseline_offset));
                },
            }
            y += row_height;
        }

        if truncated {
            let font = font_from_style(fonts, &STATS_STYLE, dpi);
            let plan = font.plan("…", Some(width), None);
            font.render(fb, TEXT_NORMAL[1], &plan, pt!(x, y + baseline_offset));
        }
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

        let border_bottom = self.rect.max.y - border_thickness as i32;
        fb.draw_rectangle(&rect![self.rect.min.x, border_bottom,
                                 self.rect.max.x, self.rect.max.y],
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
        let column_width = (self.rect.width() as i32 - 2 * padding - column_gap) / 2;
        let top = self.rect.min.y + padding;
        let max_lines = ((self.rect.height() as i32 - 2 * padding) / row_height).max(1) as usize;

        let left_x = self.rect.min.x + padding;
        let right_x = left_x + column_width + column_gap;

        self.draw_column(fb, fonts, &self.left, left_x, column_width, top, row_height, baseline_offset, max_lines);
        self.draw_column(fb, fonts, &self.right, right_x, column_width, top, row_height, baseline_offset, max_lines);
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

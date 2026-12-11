//! A minimal browser window that is opened on a URL and shown at a chosen size.

use minifb::{Key, Window, WindowOptions};

/// How large the browser window is when shown.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WindowSize {
    /// Spans the full width of the screen.
    ///
    /// # Mocked
    /// - The screen width is assumed to be 1920 px; the height is a fixed 800 px.
    FullWidth,
    /// Spans half the width of the screen.
    ///
    /// # Mocked
    /// - The screen width is assumed to be 1920 px, so this is 960 px wide; the height is a fixed 800 px.
    HalfWidth,
}

/// A minimal browser pointed at a single URL.
#[derive(Debug, Clone)]
pub struct MinimalBrowser {
    url: String,
}

impl MinimalBrowser {
    /// Creates a browser pointed at `url`. Nothing is shown until [`MinimalBrowser::show`].
    pub fn open(url: &str) -> Self {
        Self {
            url: url.to_owned(),
        }
    }

    /// Shows the browser window at `size` and blocks until it is closed or Escape is pressed.
    ///
    /// # Mocked
    /// - The page is not loaded or rendered: the window shows a plain white page
    ///   and the URL appears only in the title bar and on stdout.
    pub fn show(self, size: WindowSize) {
        let (width, height) = size.pixels();
        println!("Opening {}", self.url);
        let mut window = Window::new(&self.url, width, height, WindowOptions::default())
            .expect("failed to open browser window");
        let page = vec![BLANK_PAGE; width * height];
        while window.is_open() && !window.is_key_down(Key::Escape) {
            window
                .update_with_buffer(&page, width, height)
                .expect("failed to draw browser window");
        }
    }
}

/// Placeholder page colour (white, 0RGB).
const BLANK_PAGE: u32 = 0x00FF_FFFF;

impl WindowSize {
    /// Window dimensions in pixels.
    fn pixels(self) -> (usize, usize) {
        match self {
            WindowSize::FullWidth => (1920, 800),
            WindowSize::HalfWidth => (960, 800),
        }
    }
}

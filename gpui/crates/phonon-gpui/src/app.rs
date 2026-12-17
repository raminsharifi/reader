use std::collections::HashMap;
use std::sync::Arc;
use std::time::Instant;

use gpui::{
    AnyElement, App, Bounds, Context, Entity, ExternalPaths, FocusHandle, Focusable, KeyBinding,
    MouseButton, RenderImage, ScrollHandle, Subscription, Window, WindowBounds, WindowOptions,
    actions, div, img, prelude::*, px, relative, rgb, size,
};
use gpui_platform::application;

use crate::backend::{
    BlockKind, ComputeMode, CudaConnectStep, DocumentFormat, DocumentSection, LibraryEntry,
    LoadedDocument, PdfViewMode, PlaybackStatus, ReaderBackendHandle, SectionBlock, SidebarTab,
};
use crate::cuda_modal::{StepVisualState, render_cuda_topology_canvas};
use crate::graphics::{
    EmptySceneKind, VectorIcon, duotone_icon_element, render_ambient_aurora_canvas,
    render_book_cover_art, render_chapter_crest_canvas, render_empty_illustration_canvas,
    render_filigree_divider_canvas, render_oscilloscope_canvas, render_palette_gem_swatch,
    render_palette_preview_canvas, render_radial_progress, render_welcome_sculpture_canvas,
    vector_icon_element,
};
use crate::image_util::{CoverArtSpec, decode_render_image};
use crate::launch_intro::{LaunchOptions, render_launch_intro, ticker_interval_for_state};
use crate::state::{ActiveModal, ReaderController};
use crate::text_input::{TextInput, bind_os_key, register_text_input_bindings};
use crate::theme::{ReaderTheme, ThemeTokens, contrast_ratio};

actions!(
    phonon_reader,
    [
        OpenFileAction,
        ToggleBookmarkAction,
        ExportWavAction,
        PrevSentenceAction,
        NextSentenceAction,
        PrevSectionAction,
        NextSectionAction,
        IncreaseFontAction,
        DecreaseFontAction,
        RunOcrAction,
        TogglePlayPauseAction,
        EscapeOrStopAction,
        QuitAppAction,
        CloseWindowAction,
    ]
);

pub fn register_app_keybindings(cx: &mut App) {
    register_text_input_bindings(cx);

    let bindings: Vec<KeyBinding> = [
        bind_os_key("secondary-o", OpenFileAction, None, cx),
        bind_os_key("secondary-d", ToggleBookmarkAction, None, cx),
        bind_os_key("secondary-e", ExportWavAction, None, cx),
        bind_os_key("secondary-[", PrevSentenceAction, None, cx),
        bind_os_key("secondary-]", NextSentenceAction, None, cx),
        bind_os_key("secondary-=", IncreaseFontAction, None, cx),
        bind_os_key("secondary--", DecreaseFontAction, None, cx),
        bind_os_key("secondary-shift-o", RunOcrAction, None, cx),
        bind_os_key("alt-left", PrevSectionAction, None, cx),
        bind_os_key("alt-right", NextSectionAction, None, cx),
        bind_os_key("space", TogglePlayPauseAction, Some("!TextInput"), cx),
        bind_os_key("escape", EscapeOrStopAction, Some("!TextInput"), cx),
        bind_os_key("secondary-q", QuitAppAction, None, cx),
        bind_os_key("secondary-w", CloseWindowAction, None, cx),
    ]
    .into_iter()
    .flatten()
    .collect();

    cx.bind_keys(bindings);
}

pub fn run_desktop_app(backend: Arc<dyn ReaderBackendHandle>, options: LaunchOptions) {
    application().run(move |cx: &mut App| {
        register_app_keybindings(cx);

        let cleanup_backend = backend.clone();
        cx.on_window_closed(move |cx, _window_id| {
            if cx.windows().is_empty() {
                let _ = cleanup_backend.shutdown_and_cleanup();
                cx.quit();
            }
        })
        .detach();

        let bounds = Bounds::centered(None, size(px(1380.0), px(880.0)), cx);
        let window_backend = backend.clone();
        let window_options = options.clone();

        cx.open_window(
            WindowOptions {
                window_bounds: Some(WindowBounds::Windowed(bounds)),
                ..Default::default()
            },
            move |window, cx| {
                cx.new(|cx| PhononReaderApp::new(window_backend, window_options, window, cx))
            },
        )
        .detach_and_log_err(cx);

        cx.activate(true);
    });
}

pub struct PhononReaderApp {
    pub controller: ReaderController,
    anim_epoch: Instant,
    reduce_motion_env: bool,
    focus_handle: FocusHandle,
    reading_scroll_handle: ScrollHandle,
    search_input: Entity<TextInput>,
    cuda_address_input: Entity<TextInput>,
    model_url_input: Entity<TextInput>,
    model_id_input: Entity<TextInput>,
    image_cache: HashMap<String, Arc<RenderImage>>,
    _quit_subscription: Subscription,
}

impl Focusable for PhononReaderApp {
    fn focus_handle(&self, _: &App) -> FocusHandle {
        self.focus_handle.clone()
    }
}

impl PhononReaderApp {
    pub fn new(
        backend: Arc<dyn ReaderBackendHandle>,
        options: LaunchOptions,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let now = Instant::now();
        let reduce_motion_env = options.reduce_motion_env;
        let mut controller =
            ReaderController::new(backend, options, cfg!(target_os = "macos"), now);
        if reduce_motion_env || cx.reduce_motion() {
            controller.apply_reduce_motion(true);
        }

        let focus_handle = cx.focus_handle();

        let search_input = TextInput::new_with_return_focus(
            cx,
            "Search all chapters & pages…",
            "",
            focus_handle.clone(),
        );
        let cuda_address_input = TextInput::new_with_return_focus(
            cx,
            "user@cuda-host, ssh://user@host:2222, or https://gpu-server:8765",
            "",
            focus_handle.clone(),
        );
        let model_url_input = TextInput::new_with_return_focus(
            cx,
            "Leave empty for embedded local engine, or https://host:8765",
            controller.model_settings.backend_url.clone(),
            focus_handle.clone(),
        );
        let model_id_input = TextInput::new_with_return_focus(
            cx,
            "gradium/phonon-31m-en",
            controller.model_settings.model_id.clone(),
            focus_handle.clone(),
        );

        let weak_for_search = cx.weak_entity();
        search_input.update(cx, |input, _cx| {
            input.set_on_change(move |val, _win, app| {
                let _ = weak_for_search.update(app, |this, cx| {
                    this.controller.update_search_query(val.to_string());
                    cx.notify();
                });
            });
        });

        let weak_for_cuda_change = cx.weak_entity();
        let weak_for_cuda_submit = cx.weak_entity();
        cuda_address_input.update(cx, |input, _cx| {
            input.set_on_change(move |val, _win, app| {
                let _ = weak_for_cuda_change.update(app, |this, _cx| {
                    this.controller.cuda_modal.set_address_input(val.to_string());
                });
            });
            input.set_on_submit(move |val, _win, app| {
                let _ = weak_for_cuda_submit.update(app, |this, cx| {
                    this.controller.cuda_modal.set_address_input(val.to_string());
                    if let Ok(mode) = this
                        .controller
                        .cuda_modal
                        .start_remote_connection(&this.controller.backend)
                    {
                        this.controller.compute_mode = mode;
                    }
                    cx.notify();
                });
            });
        });

        let quit_subscription = cx.on_app_quit(|this, _cx| {
            let _ = this.controller.shutdown();
            async {}
        });

        focus_handle.focus(window, cx);

        // Background ticker driving state transitions (remote SSH step polling, sentence
        // playback auto-advance, WAV export progress) and gentle low-overhead ambient drift
        // when the workspace is in calm silent-reading mode (honoring OS/app `reduce_motion`).
        cx.spawn(async move |this, cx| {
            loop {
                let sleep_dur = cx.update(|app| {
                    let reduce_motion = app.reduce_motion();
                    this.read_with(app, |view, _| {
                        let rm = view.reduce_motion_env || reduce_motion;
                        let busy = view.controller.compute_mode.is_connecting()
                            || view.controller.playback.status == PlaybackStatus::Speaking
                            || view
                                .controller
                                .wav_export
                                .as_ref()
                                .is_some_and(|w| !w.finished);
                        ticker_interval_for_state(view.controller.intro.is_active(), busy, rm)
                    })
                    .ok()
                });

                let Some(delay) = sleep_dur else {
                    break;
                };

                cx.background_executor().timer(delay).await;

                let alive = cx.update(|app| {
                    let reduce_motion = app.reduce_motion();
                    this.update(app, |view, cx| {
                        let rm = view.reduce_motion_env || reduce_motion;
                        let rm_changed = view.controller.apply_reduce_motion(rm);
                        let intro_was_animating = view.controller.intro.is_active() && !rm;
                        let prev_chunk = view.controller.current_chunk_index;
                        let changed = view.controller.tick_frame(Instant::now()) || rm_changed;
                        if view.controller.current_chunk_index != prev_chunk {
                            view.scroll_active_sentence_into_view();
                        }
                        if intro_was_animating || changed || !rm {
                            cx.notify();
                        }
                    })
                    .is_ok()
                });

                if !alive {
                    break;
                }
            }
        })
        .detach();

        Self {
            controller,
            anim_epoch: now,
            reduce_motion_env,
            focus_handle,
            reading_scroll_handle: ScrollHandle::new(),
            search_input,
            cuda_address_input,
            model_url_input,
            model_id_input,
            image_cache: HashMap::new(),
            _quit_subscription: quit_subscription,
        }
    }

    fn anim_phase_secs(&self, cx: &App) -> f32 {
        if self.reduce_motion_env || cx.reduce_motion() {
            0.0
        } else {
            self.anim_epoch.elapsed().as_secs_f32()
        }
    }

    fn any_text_input_focused(&self, window: &Window, cx: &App) -> bool {
        self.search_input.read(cx).is_focused(window)
            || self.cuda_address_input.read(cx).is_focused(window)
            || self.model_url_input.read(cx).is_focused(window)
            || self.model_id_input.read(cx).is_focused(window)
    }

    fn sync_input_themes(&self, cx: &mut Context<Self>) {
        let theme = self.controller.theme;
        self.search_input
            .update(cx, |input, cx| input.set_theme(theme, cx));
        self.cuda_address_input
            .update(cx, |input, cx| input.set_theme(theme, cx));
        self.model_url_input
            .update(cx, |input, cx| input.set_theme(theme, cx));
        self.model_id_input
            .update(cx, |input, cx| input.set_theme(theme, cx));
    }

    fn cached_image(
        &mut self,
        cache_key: &str,
        png_bytes: Option<&[u8]>,
    ) -> Option<Arc<RenderImage>> {
        if let Some(existing) = self.image_cache.get(cache_key) {
            return Some(existing.clone());
        }
        let bytes = png_bytes?;
        let decoded = decode_render_image(bytes).ok()?;
        self.image_cache
            .insert(cache_key.to_string(), decoded.clone());
        Some(decoded)
    }

    fn scroll_active_sentence_into_view(&self) {
        let Some(section) = self.controller.current_section() else {
            return;
        };
        let target_chunk = self.controller.current_chunk_index;
        let header_children = 1 + usize::from(section.needs_ocr && !section.ocr_applied);
        for (block_idx, block) in section.blocks.iter().enumerate() {
            if block.chunks.iter().any(|c| c.chunk_index == target_chunk) {
                self.reading_scroll_handle
                    .scroll_to_item(header_children + block_idx);
                break;
            }
        }
    }

    fn prompt_open_file_dialog(&mut self, cx: &mut Context<Self>) {
        cx.spawn(async move |this, cx| {
            let picked = rfd::AsyncFileDialog::new()
                .set_title("Open EPUB or PDF in Phonon Reader")
                .add_filter("EPUB & PDF Books", &["epub", "pdf"])
                .pick_file()
                .await;

            if let Some(handle) = picked {
                let path = handle.path().to_path_buf();
                let _ = cx.update(|app| {
                    this.update(app, |view, cx| {
                        if let Err(err) = view.controller.open_document_path(&path) {
                            view.controller.status_banner =
                                Some(format!("Could not open {}: {err}", path.display()));
                        } else {
                            view.scroll_active_sentence_into_view();
                        }
                        cx.notify();
                    })
                });
            }
        })
        .detach();
    }

    fn prompt_export_wav_dialog(&mut self, cx: &mut Context<Self>) {
        if self.controller.current_doc.is_none() {
            self.controller.status_banner =
                Some("Open an EPUB or PDF book first to export chapter/page WAV audio.".into());
            cx.notify();
            return;
        }
        let default_name = self.controller.default_export_filename();
        self.controller.active_modal = ActiveModal::WavExport;
        cx.notify();

        cx.spawn(async move |this, cx| {
            let picked = rfd::AsyncFileDialog::new()
                .set_title("Export Section Narration as 24 kHz WAV")
                .add_filter("WAV Audio", &["wav"])
                .set_file_name(default_name)
                .save_file()
                .await;

            if let Some(handle) = picked {
                let target_path = handle.path().to_path_buf();
                let _ = cx.update(|app| {
                    this.update(app, |view, cx| {
                        let _ = view.controller.start_wav_export_to_path(&target_path);
                        cx.notify();
                    })
                });
            }
        })
        .detach();
    }

    fn open_model_modal(&mut self, cx: &mut Context<Self>) {
        let url = self.controller.model_settings.backend_url.clone();
        let model_id = self.controller.model_settings.model_id.clone();
        self.model_url_input
            .update(cx, |input, cx| input.set_text(url, None, cx));
        self.model_id_input
            .update(cx, |input, cx| input.set_text(model_id, None, cx));
        self.controller.active_modal = ActiveModal::ModelSettings;
        cx.notify();
    }

    fn toggle_palette_studio(&mut self, cx: &mut Context<Self>) {
        if self.controller.active_modal == ActiveModal::PaletteStudio {
            self.controller.active_modal = ActiveModal::None;
        } else {
            self.controller.active_modal = ActiveModal::PaletteStudio;
        }
        cx.notify();
    }

    // Keyboard Action Handlers
    fn on_open_file_action(&mut self, _: &OpenFileAction, _: &mut Window, cx: &mut Context<Self>) {
        self.prompt_open_file_dialog(cx);
    }

    fn on_toggle_bookmark_action(
        &mut self,
        _: &ToggleBookmarkAction,
        _: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let _ = self.controller.toggle_current_bookmark();
        cx.notify();
    }

    fn on_export_wav_action(
        &mut self,
        _: &ExportWavAction,
        _: &mut Window,
        cx: &mut Context<Self>,
    ) {
        self.prompt_export_wav_dialog(cx);
    }

    fn on_prev_sentence_action(
        &mut self,
        _: &PrevSentenceAction,
        _: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let _ = self.controller.prev_sentence();
        self.scroll_active_sentence_into_view();
        cx.notify();
    }

    fn on_next_sentence_action(
        &mut self,
        _: &NextSentenceAction,
        _: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let _ = self.controller.next_sentence();
        self.scroll_active_sentence_into_view();
        cx.notify();
    }

    fn on_prev_section_action(
        &mut self,
        _: &PrevSectionAction,
        _: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let _ = self.controller.prev_section();
        self.reading_scroll_handle.scroll_to_item(0);
        cx.notify();
    }

    fn on_next_section_action(
        &mut self,
        _: &NextSectionAction,
        _: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let _ = self.controller.next_section();
        self.reading_scroll_handle.scroll_to_item(0);
        cx.notify();
    }

    fn on_increase_font_action(
        &mut self,
        _: &IncreaseFontAction,
        _: &mut Window,
        cx: &mut Context<Self>,
    ) {
        self.controller.adjust_font_size(1);
        cx.notify();
    }

    fn on_decrease_font_action(
        &mut self,
        _: &DecreaseFontAction,
        _: &mut Window,
        cx: &mut Context<Self>,
    ) {
        self.controller.adjust_font_size(-1);
        cx.notify();
    }

    fn on_run_ocr_action(&mut self, _: &RunOcrAction, _: &mut Window, cx: &mut Context<Self>) {
        let _ = self.controller.run_ocr_on_current_section();
        cx.notify();
    }

    fn on_toggle_play_pause_action(
        &mut self,
        _: &TogglePlayPauseAction,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        if self.any_text_input_focused(window, cx) {
            return;
        }
        let _ = self.controller.toggle_play_pause();
        cx.notify();
    }

    fn on_escape_action(
        &mut self,
        _: &EscapeOrStopAction,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let input_focused = self.any_text_input_focused(window, cx);
        let _ = self.controller.handle_escape_key(input_focused);
        self.focus_handle.focus(window, cx);
        cx.notify();
    }

    fn on_quit_action(&mut self, _: &QuitAppAction, _: &mut Window, cx: &mut Context<Self>) {
        let _ = self.controller.shutdown();
        cx.quit();
    }

    fn on_close_window_action(
        &mut self,
        _: &CloseWindowAction,
        window: &mut Window,
        _cx: &mut Context<Self>,
    ) {
        let _ = self.controller.shutdown();
        window.remove_window();
    }

    // Subview Renderers

    fn render_top_header(&mut self, tokens: &ThemeTokens, cx: &mut Context<Self>) -> AnyElement {
        let has_book = self.controller.current_doc.is_some();
        let is_pdf = self
            .controller
            .current_doc
            .as_ref()
            .is_some_and(|d| d.format == DocumentFormat::Pdf);
        let bookmarked = self.controller.is_current_passage_bookmarked();
        let needs_ocr = self
            .controller
            .current_section()
            .is_some_and(|s| s.needs_ocr && !s.ocr_applied);
        let ocr_done = self
            .controller
            .current_section()
            .is_some_and(|s| s.ocr_applied);
        let compute_badge = self.controller.compute_mode.header_badge();
        let remote_connected = self.controller.compute_mode.is_remote_ssh_connected()
            || matches!(
                self.controller.compute_mode,
                ComputeMode::ConnectedRemoteUrl { .. }
            );

        let breadcrumb = if let Some(doc) = &self.controller.current_doc {
            format!("{} — {}", doc.title, doc.author)
        } else {
            format!("Phonon Reader • {}", tokens.theme.full_name())
        };

        let zoom_pct = (self.controller.pdf_zoom * 100.0).round() as usize;
        let font_pt = self.controller.font_size_pt;
        let active_theme = self.controller.theme;
        let active_pdf_mode = self.controller.pdf_view_mode;
        let palette_studio_open = self.controller.active_modal == ActiveModal::PaletteStudio;

        div()
            .id("top-header-chrome")
            .flex()
            .flex_row()
            .flex_wrap()
            .w_full()
            .px_4()
            .py_2()
            .gap_2()
            .justify_between()
            .items_center()
            .border_b_1()
            .border_color(tokens.border())
            .bg(tokens.sidebar().alpha(0.92))
            .child(
                // Left cluster: Vector brand mark, Sidebar toggle, Library back button, Book breadcrumb
                div()
                    .flex()
                    .flex_row()
                    .items_center()
                    .gap_2()
                    .child(duotone_icon_element(
                        VectorIcon::Waveform,
                        18.0,
                        tokens.accent(),
                        tokens.foil_gold(),
                    ))
                    .when(has_book, |el| {
                        el.child(
                            chrome_button(
                                "toggle-sidebar-btn",
                                tokens,
                                self.controller.sidebar_open,
                            )
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_1p5()
                            .on_mouse_down(
                                MouseButton::Left,
                                cx.listener(|this, _, window, cx| {
                                    this.controller.sidebar_open = !this.controller.sidebar_open;
                                    if !this.controller.sidebar_open
                                        && this.search_input.read(cx).is_focused(window)
                                    {
                                        this.focus_handle.focus(window, cx);
                                    }
                                    cx.notify();
                                }),
                            )
                            .child(vector_icon_element(
                                VectorIcon::SidebarPanel,
                                13.0,
                                if self.controller.sidebar_open {
                                    tokens.accent()
                                } else {
                                    tokens.text_primary()
                                },
                            ))
                            .child("Sidebar"),
                        )
                        .child(
                            chrome_button("library-home-btn", tokens, false)
                                .flex()
                                .flex_row()
                                .items_center()
                                .gap_1p5()
                                .on_mouse_down(
                                    MouseButton::Left,
                                    cx.listener(|this, _, _, cx| {
                                        this.controller.close_current_document();
                                        cx.notify();
                                    }),
                                )
                                .child(vector_icon_element(
                                    VectorIcon::ArrowLeft,
                                    13.0,
                                    tokens.accent(),
                                ))
                                .child("Library"),
                        )
                    })
                    .child(
                        div()
                            .px_1p5()
                            .text_sm()
                            .text_color(tokens.text_primary())
                            .child(breadcrumb),
                    ),
            )
            .child(
                // Right cluster: PDF controls, 8-Palette Gem Strip + Studio button, Font size, Bookmark, OCR, CUDA, Model, Export, Queue
                div()
                    .flex()
                    .flex_row()
                    .flex_wrap()
                    .items_center()
                    .gap_1p5()
                    .when(is_pdf, |el| {
                        el.child(
                            div()
                                .flex()
                                .flex_row()
                                .rounded_md()
                                .border_1()
                                .border_color(tokens.border())
                                .bg(tokens.card())
                                .children(
                                    PdfViewMode::ALL.into_iter().enumerate().map(|(idx, mode)| {
                                        let selected = mode == active_pdf_mode;
                                        div()
                                            .id(("pdf-mode", idx))
                                            .px_2()
                                            .py_1()
                                            .text_xs()
                                            .cursor_pointer()
                                            .when(selected, |s| {
                                                s.bg(tokens.primary())
                                                    .text_color(tokens.accent_fg())
                                            })
                                            .when(!selected, |s| s.text_color(tokens.text_muted()))
                                            .on_mouse_down(
                                                MouseButton::Left,
                                                cx.listener(move |this, _, _, cx| {
                                                    this.controller.pdf_view_mode = mode;
                                                    cx.notify();
                                                }),
                                            )
                                            .child(mode.label())
                                    }),
                                ),
                        )
                        .child(
                            div()
                                .flex()
                                .flex_row()
                                .items_center()
                                .rounded_md()
                                .border_1()
                                .border_color(tokens.border())
                                .bg(tokens.card())
                                .child(
                                    div()
                                        .id("pdf-zoom-out")
                                        .px_2()
                                        .py_1()
                                        .text_xs()
                                        .cursor_pointer()
                                        .text_color(tokens.text_primary())
                                        .on_mouse_down(
                                            MouseButton::Left,
                                            cx.listener(|this, _, _, cx| {
                                                this.controller.adjust_pdf_zoom(-0.15);
                                                cx.notify();
                                            }),
                                        )
                                        .child("−"),
                                )
                                .child(
                                    div()
                                        .px_1p5()
                                        .text_xs()
                                        .text_color(tokens.text_muted())
                                        .child(format!("{zoom_pct}%")),
                                )
                                .child(
                                    div()
                                        .id("pdf-zoom-in")
                                        .px_2()
                                        .py_1()
                                        .text_xs()
                                        .cursor_pointer()
                                        .text_color(tokens.text_primary())
                                        .on_mouse_down(
                                            MouseButton::Left,
                                            cx.listener(|this, _, _, cx| {
                                                this.controller.adjust_pdf_zoom(0.15);
                                                cx.notify();
                                            }),
                                        )
                                        .child("+"),
                                )
                                .child(
                                    div()
                                        .id("pdf-zoom-fit")
                                        .px_2()
                                        .py_1()
                                        .text_xs()
                                        .cursor_pointer()
                                        .border_l_1()
                                        .border_color(tokens.border())
                                        .text_color(tokens.accent())
                                        .on_mouse_down(
                                            MouseButton::Left,
                                            cx.listener(|this, _, _, cx| {
                                                this.controller.reset_pdf_zoom_fit();
                                                cx.notify();
                                            }),
                                        )
                                        .child("Fit"),
                                ),
                        )
                    })
                    .child(
                        // Multi-tone diagonal-gradient Palette Gem Swatch Strip + Palette Studio Gallery trigger
                        div()
                            .id("header-palette-gem-strip")
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_1()
                            .px_2()
                            .py_0p5()
                            .rounded_full()
                            .border_1()
                            .border_color(if palette_studio_open {
                                tokens.accent()
                            } else {
                                tokens.border()
                            })
                            .bg(tokens.card())
                            .children(ReaderTheme::ALL.into_iter().enumerate().map(
                                |(idx, theme)| {
                                    let selected = theme == active_theme;
                                    div()
                                        .id(("theme-gem-swatch", idx))
                                        .p_0p5()
                                        .rounded_full()
                                        .cursor_pointer()
                                        .hover(|s| s.bg(tokens.card_elevated()))
                                        .on_mouse_down(
                                            MouseButton::Left,
                                            cx.listener(move |this, _, _, cx| {
                                                this.controller.set_theme(theme);
                                                cx.notify();
                                            }),
                                        )
                                        .child(render_palette_gem_swatch(theme, selected, 17.0))
                                },
                            ))
                            .child(
                                div()
                                    .id("open-palette-studio-btn")
                                    .flex()
                                    .flex_row()
                                    .items_center()
                                    .gap_1()
                                    .pl_1p5()
                                    .pr_1()
                                    .py_0p5()
                                    .border_l_1()
                                    .border_color(tokens.border())
                                    .text_xs()
                                    .cursor_pointer()
                                    .text_color(if palette_studio_open {
                                        tokens.accent()
                                    } else {
                                        tokens.text_primary()
                                    })
                                    .hover(|s| s.text_color(tokens.accent()))
                                    .on_mouse_down(
                                        MouseButton::Left,
                                        cx.listener(|this, _, _, cx| {
                                            this.toggle_palette_studio(cx);
                                        }),
                                    )
                                    .child(duotone_icon_element(
                                        VectorIcon::PaletteGem,
                                        13.0,
                                        tokens.accent(),
                                        tokens.foil_gold(),
                                    ))
                                    .child(active_theme.label()),
                            ),
                    )
                    .child(
                        // Font size controls: A- | 16pt | A+
                        div()
                            .flex()
                            .flex_row()
                            .items_center()
                            .rounded_md()
                            .border_1()
                            .border_color(tokens.border())
                            .bg(tokens.card())
                            .child(
                                div()
                                    .id("font-dec-btn")
                                    .px_2()
                                    .py_1()
                                    .text_xs()
                                    .cursor_pointer()
                                    .text_color(tokens.text_primary())
                                    .on_mouse_down(
                                        MouseButton::Left,
                                        cx.listener(|this, _, _, cx| {
                                            this.controller.adjust_font_size(-1);
                                            cx.notify();
                                        }),
                                    )
                                    .child("A−"),
                            )
                            .child(
                                div()
                                    .px_1p5()
                                    .text_xs()
                                    .text_color(tokens.text_muted())
                                    .child(format!("{font_pt}pt")),
                            )
                            .child(
                                div()
                                    .id("font-inc-btn")
                                    .px_2()
                                    .py_1()
                                    .text_xs()
                                    .cursor_pointer()
                                    .text_color(tokens.text_primary())
                                    .on_mouse_down(
                                        MouseButton::Left,
                                        cx.listener(|this, _, _, cx| {
                                            this.controller.adjust_font_size(1);
                                            cx.notify();
                                        }),
                                    )
                                    .child("A+"),
                            ),
                    )
                    .when(has_book, |el| {
                        el.child(
                            chrome_button("bookmark-toggle-btn", tokens, bookmarked)
                                .flex()
                                .flex_row()
                                .items_center()
                                .gap_1p5()
                                .on_mouse_down(
                                    MouseButton::Left,
                                    cx.listener(|this, _, _, cx| {
                                        let _ = this.controller.toggle_current_bookmark();
                                        cx.notify();
                                    }),
                                )
                                .child(vector_icon_element(
                                    if bookmarked {
                                        VectorIcon::BookmarkFilled
                                    } else {
                                        VectorIcon::BookmarkOutline
                                    },
                                    13.0,
                                    if bookmarked {
                                        tokens.foil_gold()
                                    } else {
                                        tokens.text_primary()
                                    },
                                ))
                                .child(if bookmarked { "Saved" } else { "Bookmark" }),
                        )
                        .child(
                            div()
                                .id("ocr-header-btn")
                                .flex()
                                .flex_row()
                                .items_center()
                                .gap_1p5()
                                .px_2p5()
                                .py_1()
                                .rounded_md()
                                .border_1()
                                .text_xs()
                                .cursor_pointer()
                                .when(needs_ocr, |s| {
                                    s.bg(tokens.warn_badge_bg())
                                        .border_color(tokens.warn_badge_fg())
                                        .text_color(tokens.warn_badge_fg())
                                })
                                .when(!needs_ocr && ocr_done, |s| {
                                    s.bg(tokens.ocr_badge_bg())
                                        .border_color(tokens.ocr_badge_fg())
                                        .text_color(tokens.ocr_badge_fg())
                                })
                                .when(!needs_ocr && !ocr_done, |s| {
                                    s.bg(tokens.card())
                                        .border_color(tokens.border())
                                        .text_color(tokens.text_primary())
                                })
                                .on_mouse_down(
                                    MouseButton::Left,
                                    cx.listener(|this, _, _, cx| {
                                        let _ = this.controller.run_ocr_on_current_section();
                                        cx.notify();
                                    }),
                                )
                                .child(duotone_icon_element(
                                    VectorIcon::OcrPrism,
                                    13.0,
                                    if needs_ocr {
                                        tokens.warn_badge_fg()
                                    } else if ocr_done {
                                        tokens.ocr_badge_fg()
                                    } else {
                                        tokens.text_primary()
                                    },
                                    tokens.accent(),
                                ))
                                .child(if needs_ocr {
                                    "OCR • Scan"
                                } else if ocr_done {
                                    "OCR Ready"
                                } else {
                                    "OCR"
                                }),
                        )
                    })
                    .child(
                        // CUDA / Compute status chip
                        div()
                            .id("compute-cuda-chip")
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_1p5()
                            .px_2p5()
                            .py_1()
                            .rounded_md()
                            .border_1()
                            .text_xs()
                            .cursor_pointer()
                            .when(remote_connected, |s| {
                                s.bg(tokens.ocr_badge_bg())
                                    .border_color(tokens.ocr_badge_fg())
                                    .text_color(tokens.ocr_badge_fg())
                            })
                            .when(!remote_connected, |s| {
                                s.bg(tokens.card())
                                    .border_color(tokens.border())
                                    .text_color(tokens.accent())
                            })
                            .on_mouse_down(
                                MouseButton::Left,
                                cx.listener(|this, _, _, cx| {
                                    this.controller.cuda_modal.open_modal();
                                    cx.notify();
                                }),
                            )
                            .child(duotone_icon_element(
                                VectorIcon::GpuChip,
                                13.5,
                                if remote_connected {
                                    tokens.ocr_badge_fg()
                                } else {
                                    tokens.accent()
                                },
                                tokens.foil_gold(),
                            ))
                            .child(compute_badge),
                    )
                    .child(
                        chrome_button(
                            "model-modal-btn",
                            tokens,
                            self.controller.active_modal == ActiveModal::ModelSettings,
                        )
                        .flex()
                        .flex_row()
                        .items_center()
                        .gap_1p5()
                        .on_mouse_down(
                            MouseButton::Left,
                            cx.listener(|this, _, _, cx| {
                                this.open_model_modal(cx);
                            }),
                        )
                        .child(vector_icon_element(
                            VectorIcon::Waveform,
                            13.0,
                            tokens.accent(),
                        ))
                        .child("Model"),
                    )
                    .when(has_book, |el| {
                        el.child(
                            chrome_button(
                                "export-wav-btn",
                                tokens,
                                self.controller.active_modal == ActiveModal::WavExport,
                            )
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_1p5()
                            .on_mouse_down(
                                MouseButton::Left,
                                cx.listener(|this, _, _, cx| {
                                    this.prompt_export_wav_dialog(cx);
                                }),
                            )
                            .child(vector_icon_element(
                                VectorIcon::ExportWave,
                                13.0,
                                tokens.accent(),
                            ))
                            .child("Export WAV"),
                        )
                        .child(
                            chrome_button("queue-toggle-btn", tokens, self.controller.queue_open)
                                .flex()
                                .flex_row()
                                .items_center()
                                .gap_1p5()
                                .on_mouse_down(
                                    MouseButton::Left,
                                    cx.listener(|this, _, _, cx| {
                                        this.controller.queue_open = !this.controller.queue_open;
                                        cx.notify();
                                    }),
                                )
                                .child(vector_icon_element(
                                    VectorIcon::QueueList,
                                    13.0,
                                    if self.controller.queue_open {
                                        tokens.accent()
                                    } else {
                                        tokens.text_primary()
                                    },
                                ))
                                .child("Queue"),
                        )
                    }),
            )
            .into_any_element()
    }

    fn render_welcome_library_view(
        &mut self,
        tokens: &ThemeTokens,
        phase_secs: f32,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let library = self.controller.library.clone();
        let featured: Option<LibraryEntry> = library.first().cloned();

        div()
            .id("welcome-library-scroll")
            .relative()
            .flex_1()
            .w_full()
            .overflow_y_scroll()
            .p_8()
            .child(
                div()
                    .max_w(px(1080.0))
                    .mx_auto()
                    .flex()
                    .flex_col()
                    .gap_6()
                    .child(
                        // Hero Studio Card with 60fps Animated Open-Book & Sound-Ribbon Vector Sculpture
                        div()
                            .flex()
                            .flex_row()
                            .flex_wrap()
                            .justify_between()
                            .items_center()
                            .gap_6()
                            .p_6()
                            .rounded_xl()
                            .border_1()
                            .border_color(tokens.border())
                            .bg(tokens.card().alpha(0.90))
                            .shadow_md()
                            .child(
                                div()
                                    .flex()
                                    .flex_row()
                                    .items_center()
                                    .gap_5()
                                    .child(render_welcome_sculpture_canvas(*tokens, phase_secs))
                                    .child(
                                        div()
                                            .flex()
                                            .flex_col()
                                            .gap_1p5()
                                            .max_w(px(470.0))
                                            .child(
                                                div()
                                                    .flex()
                                                    .flex_row()
                                                    .items_center()
                                                    .gap_2()
                                                    .child(
                                                        div()
                                                            .px_2()
                                                            .py_0p5()
                                                            .rounded_full()
                                                            .bg(tokens.active_sentence_bg())
                                                            .text_xs()
                                                            .text_color(tokens.accent())
                                                            .child(tokens.theme.full_name()),
                                                    )
                                                    .child(
                                                        div()
                                                            .text_xs()
                                                            .text_color(tokens.foil_gold())
                                                            .child("24 kHz NEURAL STUDIO"),
                                                    ),
                                            )
                                            .child(
                                                div()
                                                    .text_2xl()
                                                    .text_color(tokens.text_primary())
                                                    .child("Phonon Document Reader"),
                                            )
                                            .child(
                                                div()
                                                    .text_xs()
                                                    .text_color(tokens.text_muted())
                                                    .child(
                                                        "Drop any .epub or .pdf anywhere in this window for GPU-rendered editorial typography, synchronized sentence narration, and offline OCR.",
                                                    ),
                                            ),
                                    ),
                            )
                            .child(
                                div()
                                    .flex()
                                    .flex_col()
                                    .items_end()
                                    .gap_2p5()
                                    .child(
                                        div()
                                            .flex()
                                            .flex_row()
                                            .flex_wrap()
                                            .gap_2()
                                            .child(
                                                div()
                                                    .id("open-file-cta")
                                                    .flex()
                                                    .flex_row()
                                                    .items_center()
                                                    .gap_2()
                                                    .px_4()
                                                    .py_2()
                                                    .rounded_lg()
                                                    .bg(tokens.primary())
                                                    .text_color(tokens.accent_fg())
                                                    .text_sm()
                                                    .cursor_pointer()
                                                    .hover(|s| s.bg(tokens.accent_hover()))
                                                    .on_mouse_down(
                                                        MouseButton::Left,
                                                        cx.listener(|this, _, _, cx| {
                                                            this.prompt_open_file_dialog(cx);
                                                        }),
                                                    )
                                                    .child(vector_icon_element(
                                                        VectorIcon::OpenBook,
                                                        15.0,
                                                        tokens.accent_fg(),
                                                    ))
                                                    .child("Open EPUB or PDF…"),
                                            )
                                            .child(
                                                chrome_button("open-demo-epub-btn", tokens, false)
                                                    .flex()
                                                    .flex_row()
                                                    .items_center()
                                                    .gap_1p5()
                                                    .px_3()
                                                    .py_2()
                                                    .on_mouse_down(
                                                        MouseButton::Left,
                                                        cx.listener(|this, _, _, cx| {
                                                            let _ = this
                                                                .controller
                                                                .open_demo_document(
                                                                    DocumentFormat::Epub,
                                                                );
                                                            cx.notify();
                                                        }),
                                                    )
                                                    .child(vector_icon_element(
                                                        VectorIcon::Waveform,
                                                        13.5,
                                                        tokens.accent(),
                                                    ))
                                                    .child("Sample EPUB"),
                                            )
                                            .child(
                                                chrome_button("open-demo-pdf-btn", tokens, false)
                                                    .flex()
                                                    .flex_row()
                                                    .items_center()
                                                    .gap_1p5()
                                                    .px_3()
                                                    .py_2()
                                                    .on_mouse_down(
                                                        MouseButton::Left,
                                                        cx.listener(|this, _, _, cx| {
                                                            let _ = this
                                                                .controller
                                                                .open_demo_document(
                                                                    DocumentFormat::Pdf,
                                                                );
                                                            cx.notify();
                                                        }),
                                                    )
                                                    .child(vector_icon_element(
                                                        VectorIcon::OcrPrism,
                                                        13.5,
                                                        tokens.foil_gold(),
                                                    ))
                                                    .child("Sample Scanned PDF"),
                                            ),
                                    )
                                    .child(
                                        div()
                                            .id("welcome-palette-gallery-cta")
                                            .flex()
                                            .flex_row()
                                            .items_center()
                                            .gap_1p5()
                                            .px_3()
                                            .py_1()
                                            .rounded_full()
                                            .border_1()
                                            .border_color(tokens.border())
                                            .bg(tokens.sidebar())
                                            .text_xs()
                                            .text_color(tokens.text_muted())
                                            .cursor_pointer()
                                            .hover(|s| {
                                                s.border_color(tokens.accent())
                                                    .text_color(tokens.accent())
                                            })
                                            .on_mouse_down(
                                                MouseButton::Left,
                                                cx.listener(|this, _, _, cx| {
                                                    this.toggle_palette_studio(cx);
                                                }),
                                            )
                                            .child(duotone_icon_element(
                                                VectorIcon::PaletteGem,
                                                13.0,
                                                tokens.accent(),
                                                tokens.foil_gold(),
                                            ))
                                            .child("Explore 8 Creative Color Palettes →"),
                                    ),
                            ),
                    )
                    .when_some(featured, |el, hero| {
                        let hero_id = hero.id.clone();
                        let progress = hero.progress_fraction();
                        let pct = (progress * 100.0).round() as usize;
                        let noun = hero.format.section_noun();
                        let motif_name = CoverArtSpec::from_title_author(&hero.title, &hero.author)
                            .motif
                            .label();
                        let resume_meta = format!(
                            "{} {} of {} • Sentence {} of {} ({pct}%)",
                            noun,
                            hero.current_section + 1,
                            hero.total_sections.max(1),
                            hero.current_chunk + 1,
                            hero.total_chunks_in_section.max(1)
                        );

                        el.child(
                            // Featured Resume Reading Hero Card with 5-Motif Vector Hardcover & Radial Progress Ring
                            div()
                                .id("resume-reading-hero")
                                .flex()
                                .flex_row()
                                .gap_6()
                                .p_6()
                                .rounded_xl()
                                .border_1()
                                .border_color(tokens.border())
                                .bg(tokens.card().alpha(0.92))
                                .shadow_md()
                                .child(render_book_cover_art(
                                    &hero.title,
                                    &hero.author,
                                    116.0,
                                    164.0,
                                    tokens,
                                ))
                                .child(
                                    div()
                                        .flex_1()
                                        .flex()
                                        .flex_col()
                                        .justify_between()
                                        .gap_3()
                                        .child(
                                            div()
                                                .flex()
                                                .flex_row()
                                                .justify_between()
                                                .items_start()
                                                .gap_4()
                                                .child(
                                                    div()
                                                        .flex()
                                                        .flex_col()
                                                        .gap_1()
                                                        .child(
                                                            div()
                                                                .flex()
                                                                .flex_row()
                                                                .items_center()
                                                                .gap_2()
                                                                .child(
                                                                    div()
                                                                        .px_2()
                                                                        .py_0p5()
                                                                        .rounded_sm()
                                                                        .bg(tokens
                                                                            .active_sentence_bg())
                                                                        .text_xs()
                                                                        .text_color(tokens.accent())
                                                                        .child("RESUME READING"),
                                                                )
                                                                .child(
                                                                    div()
                                                                        .px_2()
                                                                        .py_0p5()
                                                                        .rounded_sm()
                                                                        .border_1()
                                                                        .border_color(
                                                                            tokens.border(),
                                                                        )
                                                                        .text_xs()
                                                                        .text_color(
                                                                            tokens.text_muted(),
                                                                        )
                                                                        .child(hero.format.badge()),
                                                                )
                                                                .child(
                                                                    div()
                                                                        .px_2()
                                                                        .py_0p5()
                                                                        .rounded_sm()
                                                                        .bg(tokens.sidebar())
                                                                        .text_xs()
                                                                        .text_color(
                                                                            tokens.foil_gold(),
                                                                        )
                                                                        .child(format!(
                                                                            "Edition • {motif_name}"
                                                                        )),
                                                                ),
                                                        )
                                                        .child(
                                                            div()
                                                                .text_xl()
                                                                .text_color(tokens.text_primary())
                                                                .child(hero.title.clone()),
                                                        )
                                                        .child(
                                                            div()
                                                                .text_sm()
                                                                .text_color(tokens.text_muted())
                                                                .child(hero.author.clone()),
                                                        ),
                                                )
                                                .child(render_radial_progress(
                                                    progress, 54.0, tokens,
                                                )),
                                        )
                                        .child(
                                            div()
                                                .flex()
                                                .flex_col()
                                                .gap_2()
                                                .child(
                                                    div()
                                                        .text_xs()
                                                        .text_color(tokens.text_muted())
                                                        .child(resume_meta),
                                                )
                                                .child(
                                                    div()
                                                        .w_full()
                                                        .h(px(6.0))
                                                        .rounded_full()
                                                        .bg(tokens.sidebar())
                                                        .child(
                                                            div()
                                                                .h_full()
                                                                .w(relative(progress.max(0.03)))
                                                                .rounded_full()
                                                                .bg(tokens.progress_accent()),
                                                        ),
                                                )
                                                .child(
                                                    div()
                                                        .flex()
                                                        .flex_row()
                                                        .pt_1()
                                                        .child(
                                                            div()
                                                                .id("hero-resume-cta")
                                                                .flex()
                                                                .flex_row()
                                                                .items_center()
                                                                .gap_2()
                                                                .px_4()
                                                                .py_1p5()
                                                                .rounded_md()
                                                                .bg(tokens.primary())
                                                                .text_color(tokens.accent_fg())
                                                                .text_sm()
                                                                .cursor_pointer()
                                                                .hover(|s| {
                                                                    s.bg(tokens.accent_hover())
                                                                })
                                                                .on_mouse_down(
                                                                    MouseButton::Left,
                                                                    cx.listener(
                                                                        move |this, _, _, cx| {
                                                                            let _ = this
                                                                                .controller
                                                                                .open_library_entry(
                                                                                    &hero_id,
                                                                                );
                                                                            cx.notify();
                                                                        },
                                                                    ),
                                                                )
                                                                .child(vector_icon_element(
                                                                    VectorIcon::Play,
                                                                    13.0,
                                                                    tokens.accent_fg(),
                                                                ))
                                                                .child("Resume Reading"),
                                                        ),
                                                ),
                                        ),
                                ),
                        )
                    })
                    .child(
                        // Recent Library List with miniature 5-motif hardcovers, radial progress rings, and vector empty scene
                        div()
                            .flex()
                            .flex_col()
                            .gap_3()
                            .child(
                                div()
                                    .flex()
                                    .flex_row()
                                    .justify_between()
                                    .items_center()
                                    .child(
                                        div()
                                            .text_sm()
                                            .text_color(tokens.text_primary())
                                            .child(format!("Recent Library ({})", library.len())),
                                    )
                                    .child(
                                        div()
                                            .text_xs()
                                            .text_color(tokens.text_muted())
                                            .child("Collector covers seeded per title • up to 30 books saved with exact sentence resume"),
                                    ),
                            )
                            .when(library.is_empty(), |el| {
                                el.child(
                                    div()
                                        .p_6()
                                        .rounded_xl()
                                        .border_1()
                                        .border_color(tokens.border())
                                        .bg(tokens.card().alpha(0.88))
                                        .flex()
                                        .flex_col()
                                        .items_center()
                                        .gap_2()
                                        .child(render_empty_illustration_canvas(
                                            EmptySceneKind::Library,
                                            *tokens,
                                            phase_secs,
                                        ))
                                        .child(
                                            div()
                                                .text_sm()
                                                .text_color(tokens.text_primary())
                                                .child("Your Studio Library Is Ready"),
                                        )
                                        .child(
                                            div()
                                                .text_xs()
                                                .text_color(tokens.text_muted())
                                                .child("Open any local EPUB or PDF file, or explore one of the built-in acoustic sample editions above."),
                                        ),
                                )
                            })
                            .children(library.into_iter().enumerate().map(|(idx, entry)| {
                                let open_id = entry.id.clone();
                                let remove_id = entry.id.clone();
                                let frac = entry.progress_fraction();
                                let pct = (frac * 100.0).round() as usize;
                                let noun = entry.format.section_noun();
                                let motif = CoverArtSpec::from_title_author(&entry.title, &entry.author)
                                    .motif
                                    .label();

                                div()
                                    .id(("library-row", idx))
                                    .flex()
                                    .flex_row()
                                    .justify_between()
                                    .items_center()
                                    .px_4()
                                    .py_3()
                                    .rounded_lg()
                                    .border_1()
                                    .border_color(tokens.border())
                                    .bg(tokens.card().alpha(0.92))
                                    .cursor_pointer()
                                    .hover(|s| {
                                        s.border_color(tokens.accent()).bg(tokens.card_elevated())
                                    })
                                    .on_mouse_down(
                                        MouseButton::Left,
                                        cx.listener(move |this, _, _, cx| {
                                            let _ = this.controller.open_library_entry(&open_id);
                                            cx.notify();
                                        }),
                                    )
                                    .child(
                                        div()
                                            .flex()
                                            .flex_row()
                                            .items_center()
                                            .gap_3p5()
                                            .child(render_book_cover_art(
                                                &entry.title,
                                                &entry.author,
                                                44.0,
                                                60.0,
                                                tokens,
                                            ))
                                            .child(
                                                div()
                                                    .flex()
                                                    .flex_col()
                                                    .gap_0p5()
                                                    .child(
                                                        div()
                                                            .flex()
                                                            .flex_row()
                                                            .items_center()
                                                            .gap_2()
                                                            .child(
                                                                div()
                                                                    .px_1p5()
                                                                    .py_0p5()
                                                                    .rounded_sm()
                                                                    .bg(tokens.sidebar())
                                                                    .text_xs()
                                                                    .text_color(tokens.accent())
                                                                    .child(entry.format.badge()),
                                                            )
                                                            .child(
                                                                div()
                                                                    .text_sm()
                                                                    .text_color(
                                                                        tokens.text_primary(),
                                                                    )
                                                                    .child(entry.title.clone()),
                                                            ),
                                                    )
                                                    .child(
                                                        div()
                                                            .text_xs()
                                                            .text_color(tokens.text_muted())
                                                            .child(format!(
                                                                "{} • {} {} of {} • {pct}% • {motif}",
                                                                entry.author,
                                                                noun,
                                                                entry.current_section + 1,
                                                                entry.total_sections.max(1)
                                                            )),
                                                    ),
                                            ),
                                    )
                                    .child(
                                        div()
                                            .flex()
                                            .flex_row()
                                            .items_center()
                                            .gap_3()
                                            .child(render_radial_progress(frac, 36.0, tokens))
                                            .child(
                                                div()
                                                    .id(("remove-lib-btn", idx))
                                                    .p_1p5()
                                                    .rounded_md()
                                                    .hover(|s| s.bg(tokens.danger_badge_bg()))
                                                    .on_mouse_down(
                                                        MouseButton::Left,
                                                        cx.listener(move |this, _, _, cx| {
                                                            cx.stop_propagation();
                                                            let _ = this
                                                                .controller
                                                                .remove_library_book(&remove_id);
                                                            cx.notify();
                                                        }),
                                                    )
                                                    .child(vector_icon_element(
                                                        VectorIcon::Close,
                                                        13.0,
                                                        tokens.text_muted(),
                                                    )),
                                            ),
                                    )
                            })),
                    ),
            )
            .into_any_element()
    }

    fn render_left_sidebar(
        &mut self,
        doc: &LoadedDocument,
        tokens: &ThemeTokens,
        phase_secs: f32,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let active_tab = self.controller.sidebar_tab;
        let current_sec = self.controller.current_section_index;

        let tab_body: AnyElement = match active_tab {
            SidebarTab::Contents => div()
                .id("sidebar-toc-scroll")
                .flex_1()
                .overflow_y_scroll()
                .p_2()
                .flex()
                .flex_col()
                .gap_1()
                .children(doc.toc.iter().enumerate().map(|(idx, item)| {
                    let selected = item.section_index == current_sec;
                    let target_sec = item.section_index;
                    let indent = (item.depth as f32) * 14.0 + 10.0;
                    div()
                        .id(("toc-item", idx))
                        .pl(px(indent))
                        .pr_2p5()
                        .py_1p5()
                        .rounded_md()
                        .text_xs()
                        .cursor_pointer()
                        .flex()
                        .flex_row()
                        .items_center()
                        .gap_1p5()
                        .when(selected, |s| {
                            s.bg(tokens.active_sentence_bg())
                                .text_color(tokens.accent())
                        })
                        .when(!selected, |s| {
                            s.text_color(tokens.text_primary())
                                .hover(|h| h.bg(tokens.card()))
                        })
                        .on_mouse_down(
                            MouseButton::Left,
                            cx.listener(move |this, _, _, cx| {
                                let _ = this.controller.select_section(target_sec);
                                this.reading_scroll_handle.scroll_to_item(0);
                                cx.notify();
                            }),
                        )
                        .when(selected, |el| {
                            el.child(vector_icon_element(
                                VectorIcon::Waveform,
                                11.0,
                                tokens.accent(),
                            ))
                        })
                        .child(item.title.clone())
                }))
                .into_any_element(),

            SidebarTab::Bookmarks => {
                let bookmarks = self.controller.bookmarks.clone();
                div()
                    .id("sidebar-bookmarks-scroll")
                    .flex_1()
                    .overflow_y_scroll()
                    .p_3()
                    .flex()
                    .flex_col()
                    .gap_2()
                    .child(
                        div()
                            .id("add-bookmark-sidebar-btn")
                            .w_full()
                            .px_3()
                            .py_1p5()
                            .rounded_md()
                            .border_1()
                            .border_color(tokens.accent())
                            .bg(tokens.card())
                            .text_xs()
                            .text_color(tokens.accent())
                            .cursor_pointer()
                            .flex()
                            .flex_row()
                            .justify_center()
                            .items_center()
                            .gap_1p5()
                            .on_mouse_down(
                                MouseButton::Left,
                                cx.listener(|this, _, _, cx| {
                                    let _ = this.controller.toggle_current_bookmark();
                                    cx.notify();
                                }),
                            )
                            .child(vector_icon_element(
                                VectorIcon::BookmarkFilled,
                                12.0,
                                tokens.foil_gold(),
                            ))
                            .child("Bookmark Current Passage"),
                    )
                    .when(bookmarks.is_empty(), |el| {
                        el.child(
                            div()
                                .pt_3()
                                .p_3()
                                .rounded_lg()
                                .border_1()
                                .border_color(tokens.border())
                                .bg(tokens.card().alpha(0.75))
                                .flex()
                                .flex_col()
                                .items_center()
                                .gap_1p5()
                                .child(render_empty_illustration_canvas(
                                    EmptySceneKind::Bookmarks,
                                    *tokens,
                                    phase_secs,
                                ))
                                .child(
                                    div()
                                        .text_xs()
                                        .text_center()
                                        .text_color(tokens.text_muted())
                                        .child("No saved bookmarks yet. Press Cmd/Ctrl+D to ribbon-mark any sentence."),
                                ),
                        )
                    })
                    .children(bookmarks.into_iter().enumerate().map(|(idx, bm)| {
                        let bm_id = bm.id.clone();
                        let sec_idx = bm.section_index;
                        let chunk_idx = bm.chunk_index;
                        div()
                            .id(("bookmark-row", idx))
                            .p_2p5()
                            .rounded_md()
                            .border_1()
                            .border_color(tokens.border())
                            .bg(tokens.card())
                            .cursor_pointer()
                            .hover(|s| s.border_color(tokens.accent()))
                            .flex()
                            .flex_col()
                            .gap_1()
                            .on_mouse_down(
                                MouseButton::Left,
                                cx.listener(move |this, _, _, cx| {
                                    let _ =
                                        this.controller.jump_to_passage(sec_idx, chunk_idx, true);
                                    this.scroll_active_sentence_into_view();
                                    cx.notify();
                                }),
                            )
                            .child(
                                div()
                                    .flex()
                                    .flex_row()
                                    .justify_between()
                                    .items_center()
                                    .child(
                                        div()
                                            .flex()
                                            .flex_row()
                                            .items_center()
                                            .gap_1()
                                            .text_xs()
                                            .text_color(tokens.accent())
                                            .child(vector_icon_element(
                                                VectorIcon::BookmarkFilled,
                                                11.0,
                                                tokens.foil_gold(),
                                            ))
                                            .child(format!(
                                                "{} • #{}",
                                                bm.section_title,
                                                bm.chunk_index + 1
                                            )),
                                    )
                                    .child(
                                        div()
                                            .id(("del-bm", idx))
                                            .p_1()
                                            .rounded_sm()
                                            .hover(|s| s.bg(tokens.danger_badge_bg()))
                                            .on_mouse_down(
                                                MouseButton::Left,
                                                cx.listener(move |this, _, _, cx| {
                                                    cx.stop_propagation();
                                                    let _ = this.controller.delete_bookmark(&bm_id);
                                                    cx.notify();
                                                }),
                                            )
                                            .child(vector_icon_element(
                                                VectorIcon::Close,
                                                11.0,
                                                tokens.text_muted(),
                                            )),
                                    ),
                            )
                            .child(
                                div()
                                    .text_xs()
                                    .text_color(tokens.text_primary())
                                    .child(bm.excerpt),
                            )
                    }))
                    .into_any_element()
            }

            SidebarTab::Search => {
                let hits = self.controller.search_hits.clone();
                let query_non_empty = !self.controller.search_query.trim().is_empty();
                let show_search_scene = hits.is_empty();
                div()
                    .id("sidebar-search-pane")
                    .flex_1()
                    .flex()
                    .flex_col()
                    .p_3()
                    .gap_2p5()
                    .overflow_hidden()
                    .child(self.search_input.clone())
                    .child(
                        div()
                            .text_xs()
                            .text_color(tokens.text_muted())
                            .child(if query_non_empty {
                                format!("{} matching passages", hits.len())
                            } else {
                                "Type any word or phrase to search across the entire book.".into()
                            }),
                    )
                    .when(show_search_scene, |el| {
                        el.child(
                            div()
                                .p_3()
                                .rounded_lg()
                                .border_1()
                                .border_color(tokens.border())
                                .bg(tokens.card().alpha(0.75))
                                .flex()
                                .flex_col()
                                .items_center()
                                .gap_1()
                                .child(render_empty_illustration_canvas(
                                    EmptySceneKind::Search,
                                    *tokens,
                                    phase_secs,
                                ))
                                .child(
                                    div()
                                        .text_xs()
                                        .text_center()
                                        .text_color(tokens.text_muted())
                                        .child(if query_non_empty {
                                            "No passages matched your query."
                                        } else {
                                            "Instant full-text prism search across all chapters & OCR blocks."
                                        }),
                                ),
                        )
                    })
                    .child(
                        div()
                            .id("search-hits-scroll")
                            .flex_1()
                            .overflow_y_scroll()
                            .flex()
                            .flex_col()
                            .gap_2()
                            .children(hits.into_iter().enumerate().map(|(idx, hit)| {
                                let sec_idx = hit.section_index;
                                let chunk_idx = hit.chunk_index;
                                div()
                                    .id(("search-hit", idx))
                                    .p_2p5()
                                    .rounded_md()
                                    .border_1()
                                    .border_color(tokens.border())
                                    .bg(tokens.card())
                                    .cursor_pointer()
                                    .hover(|s| s.border_color(tokens.accent()))
                                    .flex()
                                    .flex_col()
                                    .gap_1()
                                    .on_mouse_down(
                                        MouseButton::Left,
                                        cx.listener(move |this, _, _, cx| {
                                            let _ = this
                                                .controller
                                                .jump_to_passage(sec_idx, chunk_idx, true);
                                            this.scroll_active_sentence_into_view();
                                            cx.notify();
                                        }),
                                    )
                                    .child(
                                        div()
                                            .text_xs()
                                            .text_color(tokens.accent())
                                            .child(format!(
                                                "{} • Sentence {}",
                                                hit.section_title,
                                                hit.chunk_index + 1
                                            )),
                                    )
                                    .child(
                                        div()
                                            .text_xs()
                                            .text_color(tokens.text_primary())
                                            .child(hit.snippet),
                                    )
                            })),
                    )
                    .into_any_element()
            }

            SidebarTab::Library => {
                let entries = self.controller.library.clone();
                let active_doc_id = doc.id.clone();
                div()
                    .id("sidebar-library-scroll")
                    .flex_1()
                    .overflow_y_scroll()
                    .p_3()
                    .flex()
                    .flex_col()
                    .gap_2()
                    .child(
                        div()
                            .id("sidebar-open-book-btn")
                            .w_full()
                            .px_3()
                            .py_1p5()
                            .rounded_md()
                            .bg(tokens.primary())
                            .text_color(tokens.accent_fg())
                            .text_xs()
                            .cursor_pointer()
                            .flex()
                            .flex_row()
                            .justify_center()
                            .items_center()
                            .gap_1p5()
                            .on_mouse_down(
                                MouseButton::Left,
                                cx.listener(|this, _, _, cx| {
                                    this.prompt_open_file_dialog(cx);
                                }),
                            )
                            .child(vector_icon_element(
                                VectorIcon::OpenBook,
                                12.5,
                                tokens.accent_fg(),
                            ))
                            .child("Open EPUB or PDF…"),
                    )
                    .children(entries.into_iter().enumerate().map(|(idx, item)| {
                        let is_current = item.id == active_doc_id;
                        let item_id = item.id.clone();
                        div()
                            .id(("sidebar-lib-item", idx))
                            .p_2()
                            .rounded_md()
                            .border_1()
                            .border_color(if is_current {
                                tokens.accent()
                            } else {
                                tokens.border()
                            })
                            .bg(tokens.card())
                            .cursor_pointer()
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_2p5()
                            .on_mouse_down(
                                MouseButton::Left,
                                cx.listener(move |this, _, _, cx| {
                                    let _ = this.controller.open_library_entry(&item_id);
                                    cx.notify();
                                }),
                            )
                            .child(render_book_cover_art(
                                &item.title,
                                &item.author,
                                30.0,
                                42.0,
                                tokens,
                            ))
                            .child(
                                div()
                                    .flex_1()
                                    .overflow_hidden()
                                    .flex()
                                    .flex_col()
                                    .child(
                                        div()
                                            .text_xs()
                                            .text_color(tokens.text_primary())
                                            .child(format!(
                                                "[{}] {}",
                                                item.format.badge(),
                                                item.title
                                            )),
                                    )
                                    .child(
                                        div()
                                            .text_xs()
                                            .text_color(tokens.text_muted())
                                            .child(item.author),
                                    ),
                            )
                    }))
                    .into_any_element()
            }
        };

        div()
            .w(px(284.0))
            .h_full()
            .flex()
            .flex_col()
            .border_r_1()
            .border_color(tokens.border())
            .bg(tokens.sidebar().alpha(0.90))
            .child(
                // Sidebar tab switcher with vector icons
                div()
                    .flex()
                    .flex_row()
                    .p_2()
                    .gap_1()
                    .border_b_1()
                    .border_color(tokens.border())
                    .children(SidebarTab::ALL.into_iter().enumerate().map(|(idx, tab)| {
                        let selected = tab == active_tab;
                        let tab_icon = match tab {
                            SidebarTab::Contents => VectorIcon::OpenBook,
                            SidebarTab::Bookmarks => VectorIcon::BookmarkOutline,
                            SidebarTab::Search => VectorIcon::SearchLens,
                            SidebarTab::Library => VectorIcon::Waveform,
                        };
                        let icon_col = if selected {
                            tokens.accent()
                        } else {
                            tokens.text_muted()
                        };
                        div()
                            .id(("sidebar-tab", idx))
                            .flex_1()
                            .py_1()
                            .rounded_md()
                            .text_xs()
                            .cursor_pointer()
                            .flex()
                            .flex_row()
                            .justify_center()
                            .items_center()
                            .gap_1()
                            .when(selected, |s| {
                                s.bg(tokens.card()).text_color(tokens.accent())
                            })
                            .when(!selected, |s| s.text_color(tokens.text_muted()))
                            .on_mouse_down(
                                MouseButton::Left,
                                cx.listener(move |this, _, _, cx| {
                                    this.controller.sidebar_tab = tab;
                                    cx.notify();
                                }),
                            )
                            .child(vector_icon_element(tab_icon, 11.5, icon_col))
                            .child(tab.label())
                    })),
            )
            .child(tab_body)
            .into_any_element()
    }

    fn render_center_workspace(
        &mut self,
        doc: &LoadedDocument,
        section: &DocumentSection,
        tokens: &ThemeTokens,
        phase_secs: f32,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let is_pdf = doc.format == DocumentFormat::Pdf;
        let show_text_pane = !is_pdf || self.controller.pdf_view_mode != PdfViewMode::Page;
        let show_pdf_page_pane = is_pdf && self.controller.pdf_view_mode != PdfViewMode::Text;

        let page_image = if show_pdf_page_pane {
            let key = format!(
                "pdf-page-{}-{}-{}",
                doc.id,
                section.index,
                usize::from(section.ocr_applied)
            );
            self.cached_image(&key, section.page_png.as_deref())
        } else {
            None
        };

        let noun = doc.format.section_noun();
        let total_sections = doc.sections.len().max(1);
        let section_counter = format!("{noun} {} of {total_sections}", section.index + 1);
        let active_chunk = self.controller.current_chunk_index;
        let total_chunks = section.total_chunks().max(1);
        let section_progress = ((active_chunk + 1).min(total_chunks) as f32) / total_chunks as f32;
        let is_speaking = self.controller.playback.status == PlaybackStatus::Speaking;
        let typo = self.controller.typography();
        let show_ocr_callout = section.needs_ocr && !section.ocr_applied;
        let zoom = self.controller.pdf_zoom;

        div()
            .flex_1()
            .h_full()
            .flex()
            .flex_row()
            .overflow_hidden()
            .when(show_text_pane, |workspace| {
                workspace.child(
                    div()
                        .id("reading-blocks-scroll")
                        .flex_1()
                        .h_full()
                        .overflow_y_scroll()
                        .track_scroll(&self.reading_scroll_handle)
                        .px_8()
                        .py_6()
                        .flex()
                        .flex_col()
                        .gap_4()
                        .when(show_ocr_callout, |el| {
                            el.child(
                                // Scanned-page OCR callout banner
                                div()
                                    .id("scanned-ocr-callout")
                                    .flex()
                                    .flex_row()
                                    .justify_between()
                                    .items_center()
                                    .p_4()
                                    .rounded_lg()
                                    .border_1()
                                    .border_color(tokens.warn_badge_fg())
                                    .bg(tokens.warn_badge_bg())
                                    .child(
                                        div()
                                            .flex()
                                            .flex_row()
                                            .items_center()
                                            .gap_3()
                                            .child(duotone_icon_element(
                                                VectorIcon::OcrPrism,
                                                22.0,
                                                tokens.warn_badge_fg(),
                                                tokens.accent(),
                                            ))
                                            .child(
                                                div()
                                                    .flex()
                                                    .flex_col()
                                                    .gap_0p5()
                                                    .child(
                                                        div()
                                                            .text_sm()
                                                            .text_color(tokens.warn_badge_fg())
                                                            .child("Scanned Page / Embedded Figure Detected"),
                                                    )
                                                    .child(
                                                        div()
                                                            .text_xs()
                                                            .text_color(tokens.text_primary())
                                                            .child("Run 100% offline OCR to extract narratable sentences from this page."),
                                                    ),
                                            ),
                                    )
                                    .child(
                                        div()
                                            .id("run-offline-ocr-banner-btn")
                                            .flex()
                                            .flex_row()
                                            .items_center()
                                            .gap_1p5()
                                            .px_3()
                                            .py_1p5()
                                            .rounded_md()
                                            .bg(tokens.primary())
                                            .text_color(tokens.accent_fg())
                                            .text_xs()
                                            .cursor_pointer()
                                            .on_mouse_down(
                                                MouseButton::Left,
                                                cx.listener(|this, _, _, cx| {
                                                    let _ = this
                                                        .controller
                                                        .run_ocr_on_current_section();
                                                    cx.notify();
                                                }),
                                            )
                                            .child(vector_icon_element(
                                                VectorIcon::OcrPrism,
                                                13.0,
                                                tokens.accent_fg(),
                                            ))
                                            .child("Run Offline OCR"),
                                    ),
                            )
                        })
                        .child(
                            // Single combined Section Header + Ornamental Chapter Crest container
                            // (preserves `header_children` scroll index mapping 1:1!)
                            div()
                                .flex()
                                .flex_col()
                                .gap_2()
                                .pb_3()
                                .border_b_1()
                                .border_color(tokens.border())
                                .child(render_chapter_crest_canvas(
                                    *tokens,
                                    section.index,
                                    phase_secs,
                                ))
                                .child(
                                    div()
                                        .flex()
                                        .flex_row()
                                        .justify_between()
                                        .items_center()
                                        .gap_3()
                                        .child(
                                            div()
                                                .flex()
                                                .flex_row()
                                                .items_center()
                                                .gap_3()
                                                .child(render_radial_progress(
                                                    section_progress,
                                                    38.0,
                                                    tokens,
                                                ))
                                                .child(
                                                    div()
                                                        .flex()
                                                        .flex_col()
                                                        .gap_0p5()
                                                        .child(
                                                            div()
                                                                .text_xs()
                                                                .text_color(tokens.accent())
                                                                .child(section_counter),
                                                        )
                                                        .child(
                                                            div()
                                                                .text_lg()
                                                                .text_color(tokens.text_primary())
                                                                .child(section.title.clone()),
                                                        ),
                                                ),
                                        )
                                        .child(
                                            div()
                                                .flex()
                                                .flex_row()
                                                .gap_1p5()
                                                .child(
                                                    chrome_button(
                                                        "sec-prev-header-btn",
                                                        tokens,
                                                        false,
                                                    )
                                                    .flex()
                                                    .flex_row()
                                                    .items_center()
                                                    .gap_1()
                                                    .on_mouse_down(
                                                        MouseButton::Left,
                                                        cx.listener(|this, _, _, cx| {
                                                            let _ = this.controller.prev_section();
                                                            this.reading_scroll_handle
                                                                .scroll_to_item(0);
                                                            cx.notify();
                                                        }),
                                                    )
                                                    .child(vector_icon_element(
                                                        VectorIcon::ChapterPrev,
                                                        12.5,
                                                        tokens.text_primary(),
                                                    ))
                                                    .child("Prev"),
                                                )
                                                .child(
                                                    chrome_button(
                                                        "sec-next-header-btn",
                                                        tokens,
                                                        false,
                                                    )
                                                    .flex()
                                                    .flex_row()
                                                    .items_center()
                                                    .gap_1()
                                                    .on_mouse_down(
                                                        MouseButton::Left,
                                                        cx.listener(|this, _, _, cx| {
                                                            let _ = this.controller.next_section();
                                                            this.reading_scroll_handle
                                                                .scroll_to_item(0);
                                                            cx.notify();
                                                        }),
                                                    )
                                                    .child("Next")
                                                    .child(vector_icon_element(
                                                        VectorIcon::ChapterNext,
                                                        12.5,
                                                        tokens.text_primary(),
                                                    )),
                                                ),
                                        ),
                                ),
                        )
                        .children(section.blocks.iter().enumerate().map(|(b_idx, block)| {
                            render_section_block(
                                b_idx,
                                block,
                                active_chunk,
                                is_speaking,
                                typo,
                                tokens,
                                cx,
                            )
                        }))
                        .child(render_filigree_divider_canvas(*tokens)),
                )
            })
            .when(show_pdf_page_pane, |workspace| {
                let scaled_w = (410.0 * zoom).round();
                let scaled_h = (564.0 * zoom).round();

                workspace.child(
                    div()
                        .id("pdf-visual-page-scroll")
                        .flex_1()
                        .h_full()
                        .overflow_scroll()
                        .border_l_1()
                        .border_color(tokens.border())
                        .bg(tokens.sidebar().alpha(0.88))
                        .p_6()
                        .flex()
                        .flex_col()
                        .items_center()
                        .gap_3()
                        .child(
                            div()
                                .text_xs()
                                .text_color(tokens.text_muted())
                                .child(format!(
                                    "High-DPI Visual PDF Preview • Page {} • Zoom {}%",
                                    section.index + 1,
                                    (zoom * 100.0).round() as usize
                                )),
                        )
                        .child(if let Some(render_img) = page_image {
                            img(render_img)
                                .w(px(scaled_w))
                                .h(px(scaled_h))
                                .rounded_md()
                                .border_1()
                                .border_color(tokens.border())
                                .shadow_lg()
                                .into_any_element()
                        } else {
                            div()
                                .w(px(scaled_w))
                                .h(px(scaled_h))
                                .rounded_md()
                                .border_1()
                                .border_color(tokens.border())
                                .bg(tokens.card())
                                .flex()
                                .items_center()
                                .justify_center()
                                .text_sm()
                                .text_color(tokens.text_muted())
                                .child("Rendered PDF Page Preview")
                                .into_any_element()
                        }),
                )
            })
            .into_any_element()
    }

    fn render_right_queue_panel(
        &self,
        section: &DocumentSection,
        tokens: &ThemeTokens,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let active_chunk = self.controller.current_chunk_index;
        let status = self.controller.playback.status;
        let chunks: Vec<(usize, String)> = section
            .all_chunks()
            .into_iter()
            .map(|c| (c.chunk_index, c.text.clone()))
            .collect();

        div()
            .w(px(272.0))
            .h_full()
            .flex()
            .flex_col()
            .border_l_1()
            .border_color(tokens.border())
            .bg(tokens.sidebar().alpha(0.90))
            .child(
                div()
                    .px_3()
                    .py_2p5()
                    .border_b_1()
                    .border_color(tokens.border())
                    .flex()
                    .flex_row()
                    .justify_between()
                    .items_center()
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_1p5()
                            .text_xs()
                            .text_color(tokens.text_primary())
                            .child(vector_icon_element(
                                VectorIcon::QueueList,
                                13.0,
                                tokens.accent(),
                            ))
                            .child(format!("Sentence Queue ({})", chunks.len())),
                    )
                    .child(
                        div()
                            .text_xs()
                            .text_color(tokens.accent())
                            .child(match status {
                                PlaybackStatus::Speaking => "Live",
                                PlaybackStatus::Buffering => "Buffering",
                                PlaybackStatus::Paused => "Paused",
                                PlaybackStatus::Stopped => "Ready",
                            }),
                    ),
            )
            .child(
                div()
                    .id("right-queue-scroll")
                    .flex_1()
                    .overflow_y_scroll()
                    .p_2()
                    .flex()
                    .flex_col()
                    .gap_1p5()
                    .children(chunks.into_iter().map(|(chunk_idx, text)| {
                        let is_active = chunk_idx == active_chunk;
                        let badge = if is_active {
                            match status {
                                PlaybackStatus::Speaking => "Speaking",
                                PlaybackStatus::Buffering => "Buffering",
                                PlaybackStatus::Paused => "Paused",
                                PlaybackStatus::Stopped => "Selected",
                            }
                        } else if chunk_idx > active_chunk
                            && matches!(status, PlaybackStatus::Speaking | PlaybackStatus::Paused)
                        {
                            "Queued"
                        } else {
                            ""
                        };

                        div()
                            .id(("queue-chunk", chunk_idx))
                            .p_2()
                            .rounded_md()
                            .border_1()
                            .cursor_pointer()
                            .when(is_active, |s| {
                                s.bg(tokens.active_sentence_bg())
                                    .border_color(tokens.accent())
                            })
                            .when(!is_active, |s| {
                                s.bg(tokens.card())
                                    .border_color(tokens.border())
                                    .hover(|h| h.border_color(tokens.accent()))
                            })
                            .on_mouse_down(
                                MouseButton::Left,
                                cx.listener(move |this, _, _, cx| {
                                    let _ = this.controller.click_sentence(chunk_idx);
                                    this.scroll_active_sentence_into_view();
                                    cx.notify();
                                }),
                            )
                            .child(
                                div()
                                    .flex()
                                    .flex_row()
                                    .justify_between()
                                    .items_center()
                                    .child(
                                        div()
                                            .text_xs()
                                            .text_color(tokens.text_muted())
                                            .child(format!("#{}", chunk_idx + 1)),
                                    )
                                    .when(!badge.is_empty(), |el| {
                                        el.child(
                                            div()
                                                .flex()
                                                .flex_row()
                                                .items_center()
                                                .gap_1()
                                                .text_xs()
                                                .text_color(tokens.accent())
                                                .when(is_active, |b| {
                                                    b.child(vector_icon_element(
                                                        VectorIcon::Waveform,
                                                        11.0,
                                                        tokens.foil_gold(),
                                                    ))
                                                })
                                                .child(badge),
                                        )
                                    }),
                            )
                            .child(
                                div()
                                    .text_xs()
                                    .text_color(tokens.text_primary())
                                    .child(truncate_preview(&text, 92)),
                            )
                    })),
            )
            .into_any_element()
    }

    fn render_bottom_transport_bar(
        &self,
        tokens: &ThemeTokens,
        phase_secs: f32,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let status = self.controller.playback.status;
        let (play_icon, play_label) = match status {
            PlaybackStatus::Speaking => (VectorIcon::Pause, "Pause"),
            PlaybackStatus::Buffering => (VectorIcon::Waveform, "Buffering"),
            PlaybackStatus::Paused => (VectorIcon::Play, "Resume"),
            PlaybackStatus::Stopped => (VectorIcon::Play, "Play"),
        };
        let progress_readout = self.controller.sentence_progress_label();
        let active_text = self.controller.current_chunk_text().unwrap_or("");
        let voice_name = self.controller.active_voice_name();
        let speed = self.controller.playback.speed;
        let muted = self.controller.playback.muted;
        let volume = self.controller.playback.volume;
        let vol_pct = (volume * 100.0).round() as usize;

        div()
            .id("bottom-transport-bar")
            .w_full()
            .px_4()
            .py_2()
            .border_t_1()
            .border_color(tokens.border())
            .bg(tokens.sidebar().alpha(0.94))
            .flex()
            .flex_row()
            .flex_wrap()
            .justify_between()
            .items_center()
            .gap_3()
            .child(
                // Left transport deck with crisp geometric vector icons
                div()
                    .flex()
                    .flex_row()
                    .items_center()
                    .gap_1p5()
                    .child(
                        chrome_button("transport-prev-sec", tokens, false)
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_1()
                            .on_mouse_down(
                                MouseButton::Left,
                                cx.listener(|this, _, _, cx| {
                                    let _ = this.controller.prev_section();
                                    this.reading_scroll_handle.scroll_to_item(0);
                                    cx.notify();
                                }),
                            )
                            .child(duotone_icon_element(
                                VectorIcon::ChapterPrev,
                                13.5,
                                tokens.text_primary(),
                                tokens.accent(),
                            ))
                            .child("Sect"),
                    )
                    .child(
                        chrome_button("transport-prev-sent", tokens, false)
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_1()
                            .on_mouse_down(
                                MouseButton::Left,
                                cx.listener(|this, _, _, cx| {
                                    let _ = this.controller.prev_sentence();
                                    this.scroll_active_sentence_into_view();
                                    cx.notify();
                                }),
                            )
                            .child(duotone_icon_element(
                                VectorIcon::SkipPrev,
                                13.5,
                                tokens.text_primary(),
                                tokens.accent_secondary(),
                            ))
                            .child("Sent"),
                    )
                    .child(
                        div()
                            .id("transport-play-pause")
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_1p5()
                            .px_4()
                            .py_1p5()
                            .rounded_md()
                            .bg(tokens.primary())
                            .text_color(tokens.accent_fg())
                            .text_xs()
                            .cursor_pointer()
                            .hover(|s| s.bg(tokens.accent_hover()))
                            .on_mouse_down(
                                MouseButton::Left,
                                cx.listener(|this, _, _, cx| {
                                    let _ = this.controller.toggle_play_pause();
                                    cx.notify();
                                }),
                            )
                            .child(vector_icon_element(play_icon, 13.5, tokens.accent_fg()))
                            .child(play_label),
                    )
                    .child(
                        chrome_button("transport-stop", tokens, false)
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_1()
                            .on_mouse_down(
                                MouseButton::Left,
                                cx.listener(|this, _, _, cx| {
                                    let _ = this.controller.stop_playback();
                                    cx.notify();
                                }),
                            )
                            .child(vector_icon_element(
                                VectorIcon::Stop,
                                12.5,
                                tokens.text_primary(),
                            ))
                            .child("Stop"),
                    )
                    .child(
                        chrome_button("transport-next-sent", tokens, false)
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_1()
                            .on_mouse_down(
                                MouseButton::Left,
                                cx.listener(|this, _, _, cx| {
                                    let _ = this.controller.next_sentence();
                                    this.scroll_active_sentence_into_view();
                                    cx.notify();
                                }),
                            )
                            .child("Sent")
                            .child(duotone_icon_element(
                                VectorIcon::SkipNext,
                                13.5,
                                tokens.text_primary(),
                                tokens.accent_secondary(),
                            )),
                    )
                    .child(
                        chrome_button("transport-next-sec", tokens, false)
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_1()
                            .on_mouse_down(
                                MouseButton::Left,
                                cx.listener(|this, _, _, cx| {
                                    let _ = this.controller.next_section();
                                    this.reading_scroll_handle.scroll_to_item(0);
                                    cx.notify();
                                }),
                            )
                            .child("Sect")
                            .child(duotone_icon_element(
                                VectorIcon::ChapterNext,
                                13.5,
                                tokens.text_primary(),
                                tokens.accent(),
                            )),
                    ),
            )
            .child(
                // Center stage: Live 60fps Dual-Ribbon Harmonic Oscilloscope & Spectrum Visualizer + readout
                div()
                    .flex()
                    .flex_row()
                    .items_center()
                    .gap_3()
                    .child(render_oscilloscope_canvas(
                        *tokens,
                        status,
                        speed,
                        volume,
                        muted,
                        active_text,
                        phase_secs,
                    ))
                    .child(
                        div()
                            .text_xs()
                            .text_color(tokens.text_primary())
                            .child(progress_readout),
                    ),
            )
            .child(
                // Right controls: Voice selector pill, Speed (0.50x - 2.00x), Vector Mute + Volume bar
                div()
                    .flex()
                    .flex_row()
                    .items_center()
                    .gap_2()
                    .child(
                        chrome_button("voice-cycle-pill", tokens, false)
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_1p5()
                            .on_mouse_down(
                                MouseButton::Left,
                                cx.listener(|this, _, _, cx| {
                                    let _ = this.controller.cycle_voice();
                                    cx.notify();
                                }),
                            )
                            .child(duotone_icon_element(
                                VectorIcon::Waveform,
                                12.5,
                                tokens.accent(),
                                tokens.foil_gold(),
                            ))
                            .child(format!("Voice: {voice_name}")),
                    )
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .items_center()
                            .rounded_md()
                            .border_1()
                            .border_color(tokens.border())
                            .bg(tokens.card())
                            .child(
                                div()
                                    .id("speed-down-btn")
                                    .px_2()
                                    .py_1()
                                    .text_xs()
                                    .cursor_pointer()
                                    .text_color(tokens.text_primary())
                                    .on_mouse_down(
                                        MouseButton::Left,
                                        cx.listener(|this, _, _, cx| {
                                            let _ = this.controller.step_speed(-0.25);
                                            cx.notify();
                                        }),
                                    )
                                    .child("−"),
                            )
                            .child(
                                div()
                                    .px_2()
                                    .text_xs()
                                    .text_color(tokens.accent())
                                    .child(format!("{speed:.2}x")),
                            )
                            .child(
                                div()
                                    .id("speed-up-btn")
                                    .px_2()
                                    .py_1()
                                    .text_xs()
                                    .cursor_pointer()
                                    .text_color(tokens.text_primary())
                                    .on_mouse_down(
                                        MouseButton::Left,
                                        cx.listener(|this, _, _, cx| {
                                            let _ = this.controller.step_speed(0.25);
                                            cx.notify();
                                        }),
                                    )
                                    .child("+"),
                            ),
                    )
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_1p5()
                            .px_2()
                            .py_1()
                            .rounded_md()
                            .border_1()
                            .border_color(tokens.border())
                            .bg(tokens.card())
                            .child(
                                div()
                                    .id("mute-toggle-btn")
                                    .flex()
                                    .flex_row()
                                    .items_center()
                                    .gap_1()
                                    .text_xs()
                                    .cursor_pointer()
                                    .text_color(if muted {
                                        tokens.danger_badge_fg()
                                    } else {
                                        tokens.text_primary()
                                    })
                                    .on_mouse_down(
                                        MouseButton::Left,
                                        cx.listener(|this, _, _, cx| {
                                            let _ = this.controller.toggle_mute();
                                            cx.notify();
                                        }),
                                    )
                                    .child(duotone_icon_element(
                                        if muted {
                                            VectorIcon::VolumeMuted
                                        } else {
                                            VectorIcon::VolumeHigh
                                        },
                                        14.0,
                                        if muted {
                                            tokens.danger_badge_fg()
                                        } else {
                                            tokens.text_primary()
                                        },
                                        tokens.accent(),
                                    )),
                            )
                            .child(
                                div()
                                    .id("vol-down-btn")
                                    .px_1()
                                    .text_xs()
                                    .cursor_pointer()
                                    .text_color(tokens.text_muted())
                                    .on_mouse_down(
                                        MouseButton::Left,
                                        cx.listener(|this, _, _, cx| {
                                            let v = this.controller.playback.volume;
                                            let _ = this.controller.set_volume(v - 0.10);
                                            cx.notify();
                                        }),
                                    )
                                    .child("−"),
                            )
                            .child(
                                div()
                                    .w(px(54.0))
                                    .h(px(6.0))
                                    .rounded_full()
                                    .bg(tokens.sidebar())
                                    .child(
                                        div()
                                            .h_full()
                                            .w(relative(if muted { 0.0 } else { volume }))
                                            .rounded_full()
                                            .bg(tokens.progress_accent()),
                                    ),
                            )
                            .child(
                                div()
                                    .id("vol-up-btn")
                                    .px_1()
                                    .text_xs()
                                    .cursor_pointer()
                                    .text_color(tokens.text_muted())
                                    .on_mouse_down(
                                        MouseButton::Left,
                                        cx.listener(|this, _, _, cx| {
                                            let v = this.controller.playback.volume;
                                            let _ = this.controller.set_volume(v + 0.10);
                                            cx.notify();
                                        }),
                                    )
                                    .child("+"),
                            )
                            .child(
                                div()
                                    .text_xs()
                                    .text_color(tokens.text_muted())
                                    .child(format!("{vol_pct}%")),
                            ),
                    ),
            )
            .into_any_element()
    }

    fn render_palette_studio_modal(
        &self,
        tokens: &ThemeTokens,
        phase_secs: f32,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let active_theme = self.controller.theme;

        div()
            .id("palette-studio-modal-backdrop")
            .absolute()
            .inset_0()
            .flex()
            .items_center()
            .justify_center()
            .bg(tokens.modal_backdrop())
            .on_mouse_down(
                MouseButton::Left,
                cx.listener(|this, _, _, cx| {
                    this.controller.active_modal = ActiveModal::None;
                    cx.notify();
                }),
            )
            .child(
                div()
                    .id("palette-studio-dialog")
                    .w(px(920.0))
                    .max_h(px(720.0))
                    .overflow_y_scroll()
                    .p_6()
                    .rounded_xl()
                    .border_1()
                    .border_color(tokens.border())
                    .bg(tokens.card())
                    .shadow_lg()
                    .flex()
                    .flex_col()
                    .gap_4()
                    .on_mouse_down(MouseButton::Left, |_, _, cx| {
                        cx.stop_propagation();
                    })
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .justify_between()
                            .items_center()
                            .child(
                                div()
                                    .flex()
                                    .flex_row()
                                    .items_center()
                                    .gap_3()
                                    .child(duotone_icon_element(
                                        VectorIcon::PaletteGem,
                                        24.0,
                                        tokens.accent(),
                                        tokens.foil_gold(),
                                    ))
                                    .child(
                                        div()
                                            .flex()
                                            .flex_col()
                                            .gap_0p5()
                                            .child(
                                                div()
                                                    .text_xs()
                                                    .text_color(tokens.accent())
                                                    .child("ART-DIRECTED COLOR STUDIO • 8 SIGNATURE PALETTES"),
                                            )
                                            .child(
                                                div()
                                                    .text_lg()
                                                    .text_color(tokens.text_primary())
                                                    .child("Choose Your Reading & Acoustic Atmosphere"),
                                            ),
                                    ),
                            )
                            .child(
                                chrome_button("close-palette-studio-btn", tokens, false)
                                    .flex()
                                    .flex_row()
                                    .items_center()
                                    .gap_1()
                                    .on_mouse_down(
                                        MouseButton::Left,
                                        cx.listener(|this, _, window, cx| {
                                            this.controller.active_modal = ActiveModal::None;
                                            this.focus_handle.focus(window, cx);
                                            cx.notify();
                                        }),
                                    )
                                    .child(vector_icon_element(
                                        VectorIcon::Close,
                                        12.0,
                                        tokens.text_primary(),
                                    ))
                                    .child("Done"),
                            ),
                    )
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .flex_wrap()
                            .gap_3()
                            .children(ReaderTheme::ALL.into_iter().enumerate().map(
                                |(idx, theme)| {
                                    let pal = theme.palette();
                                    let selected = theme == active_theme;
                                    let cr = contrast_ratio(pal.text_primary_hex, pal.canvas_hex);
                                    let swatches = [
                                        pal.canvas_hex,
                                        pal.accent_hex,
                                        pal.accent_secondary_hex,
                                        pal.aurora_c_hex,
                                        pal.foil_gold_hex,
                                    ];

                                    div()
                                        .id(("palette-gallery-card", idx))
                                        .w(px(206.0))
                                        .p_3()
                                        .rounded_lg()
                                        .border_1()
                                        .border_color(if selected {
                                            tokens.accent()
                                        } else {
                                            tokens.border()
                                        })
                                        .bg(if selected {
                                            tokens.active_sentence_bg()
                                        } else {
                                            tokens.sidebar()
                                        })
                                        .cursor_pointer()
                                        .hover(|s| s.border_color(tokens.accent()))
                                        .flex()
                                        .flex_col()
                                        .gap_2()
                                        .on_mouse_down(
                                            MouseButton::Left,
                                            cx.listener(move |this, _, _, cx| {
                                                this.controller.set_theme(theme);
                                                cx.notify();
                                            }),
                                        )
                                        .child(render_palette_preview_canvas(theme, phase_secs))
                                        .child(
                                            div()
                                                .flex()
                                                .flex_row()
                                                .justify_between()
                                                .items_center()
                                                .child(
                                                    div()
                                                        .flex()
                                                        .flex_row()
                                                        .items_center()
                                                        .gap_1p5()
                                                        .child(render_palette_gem_swatch(
                                                            theme, selected, 16.0,
                                                        ))
                                                        .child(
                                                            div()
                                                                .text_xs()
                                                                .text_color(tokens.text_primary())
                                                                .child(theme.full_name()),
                                                        ),
                                                )
                                                .when(selected, |el| {
                                                    el.child(vector_icon_element(
                                                        VectorIcon::Check,
                                                        13.0,
                                                        tokens.accent(),
                                                    ))
                                                }),
                                        )
                                        .child(
                                            div()
                                                .text_xs()
                                                .text_color(tokens.text_muted())
                                                .child(theme.subtitle()),
                                        )
                                        .child(
                                            div()
                                                .flex()
                                                .flex_row()
                                                .justify_between()
                                                .items_center()
                                                .pt_0p5()
                                                .child(
                                                    div()
                                                        .flex()
                                                        .flex_row()
                                                        .gap_1()
                                                        .children(swatches.into_iter().map(
                                                            |hex_col| {
                                                                div()
                                                                    .size(px(12.0))
                                                                    .rounded_full()
                                                                    .border_1()
                                                                    .border_color(tokens.border())
                                                                    .bg(rgb(hex_col))
                                                            },
                                                        )),
                                                )
                                                .child(
                                                    div()
                                                        .text_xs()
                                                        .text_color(tokens.foil_gold())
                                                        .child(format!("AAA {cr:.1}:1")),
                                                ),
                                        )
                                },
                            )),
                    ),
            )
            .into_any_element()
    }

    fn render_cuda_compute_modal(
        &self,
        tokens: &ThemeTokens,
        phase_secs: f32,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let mode = self.controller.compute_mode.clone();
        let err_msg = self.controller.cuda_modal.last_error.clone();
        let local_button_label = if cfg!(target_os = "macos") {
            "No CUDA — Use This Mac's Hardware"
        } else {
            "No Remote CUDA — Use Local Hardware"
        };

        let connected_summary: Option<(String, bool)> = match &mode {
            ComputeMode::ConnectedCudaSsh {
                gpu_name,
                target,
                tunnel_url,
            } => Some((
                format!("Connected: {gpu_name} (via SSH {target} → {tunnel_url})"),
                true,
            )),
            ComputeMode::ConnectedRemoteUrl { gpu_name, url } => {
                Some((format!("Connected: {gpu_name} ({url})"), false))
            }
            _ => None,
        };

        div()
            .id("cuda-compute-modal-backdrop")
            .absolute()
            .inset_0()
            .flex()
            .items_center()
            .justify_center()
            .bg(tokens.modal_backdrop())
            .child(
                div()
                    .w(px(640.0))
                    .p_6()
                    .rounded_xl()
                    .border_1()
                    .border_color(tokens.border())
                    .bg(tokens.card())
                    .shadow_lg()
                    .flex()
                    .flex_col()
                    .gap_3p5()
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .justify_between()
                            .items_center()
                            .child(
                                div()
                                    .flex()
                                    .flex_row()
                                    .items_center()
                                    .gap_3()
                                    .child(duotone_icon_element(
                                        VectorIcon::GpuChip,
                                        22.0,
                                        tokens.accent(),
                                        tokens.foil_gold(),
                                    ))
                                    .child(
                                        div()
                                            .flex()
                                            .flex_col()
                                            .gap_0p5()
                                            .child(
                                                div()
                                                    .text_xs()
                                                    .text_color(tokens.accent())
                                                    .child("COMPUTE ACCELERATION TOPOLOGY"),
                                            )
                                            .child(
                                                div()
                                                    .text_lg()
                                                    .text_color(tokens.text_primary())
                                                    .child("Do you have access to a CUDA machine?"),
                                            ),
                                    ),
                            )
                            .child(
                                chrome_button("close-cuda-modal-btn", tokens, false)
                                    .flex()
                                    .flex_row()
                                    .items_center()
                                    .gap_1()
                                    .on_mouse_down(
                                        MouseButton::Left,
                                        cx.listener(|this, _, window, cx| {
                                            let _ = this.controller.dismiss_cuda_modal();
                                            this.focus_handle.focus(window, cx);
                                            cx.notify();
                                        }),
                                    )
                                    .child(vector_icon_element(
                                        VectorIcon::Close,
                                        12.0,
                                        tokens.text_primary(),
                                    ))
                                    .child("Close"),
                            ),
                    )
                    .child(render_cuda_topology_canvas(&mode, *tokens, phase_secs))
                    .child(
                        div()
                            .text_xs()
                            .text_color(tokens.text_muted())
                            .child(
                                "Phonon can automatically SSH into your remote NVIDIA Linux machine (just like VS Code Server), forward an encrypted loopback tunnel, and clean up automatically when you quit — or run 100% locally on your hardware.",
                            ),
                    )
                    .child(
                        // Path 1: Remote CUDA over SSH or URL
                        div()
                            .p_4()
                            .rounded_lg()
                            .border_1()
                            .border_color(tokens.border())
                            .bg(tokens.card_elevated())
                            .flex()
                            .flex_col()
                            .gap_3()
                            .child(
                                div()
                                    .text_sm()
                                    .text_color(tokens.text_primary())
                                    .child(
                                        "1. Connect Remote CUDA Machine (VS Code Server-style SSH or URL)",
                                    ),
                            )
                            .child(self.cuda_address_input.clone())
                            .child(
                                div()
                                    .flex()
                                    .flex_row()
                                    .gap_2()
                                    .child(
                                        div()
                                            .id("connect-remote-cuda-btn")
                                            .px_3p5()
                                            .py_1p5()
                                            .rounded_md()
                                            .bg(tokens.primary())
                                            .text_color(tokens.accent_fg())
                                            .text_xs()
                                            .cursor_pointer()
                                            .on_mouse_down(
                                                MouseButton::Left,
                                                cx.listener(|this, _, _, cx| {
                                                    let typed = this
                                                        .cuda_address_input
                                                        .read(cx)
                                                        .text()
                                                        .to_string();
                                                    this.controller
                                                        .cuda_modal
                                                        .set_address_input(typed);
                                                    if let Ok(next_mode) = this
                                                        .controller
                                                        .cuda_modal
                                                        .start_remote_connection(
                                                            &this.controller.backend,
                                                        )
                                                    {
                                                        this.controller.compute_mode = next_mode;
                                                    }
                                                    cx.notify();
                                                }),
                                            )
                                            .child("Connect Remote CUDA"),
                                    )
                                    .when(
                                        matches!(
                                            mode,
                                            ComputeMode::ConnectedCudaSsh { .. }
                                                | ComputeMode::ConnectingRemote { .. }
                                                | ComputeMode::ConnectedRemoteUrl { .. }
                                        ),
                                        |el| {
                                            el.child(
                                                div()
                                                    .id("disconnect-cleanup-cuda-btn")
                                                    .px_3()
                                                    .py_1p5()
                                                    .rounded_md()
                                                    .border_1()
                                                    .border_color(tokens.danger_badge_fg())
                                                    .bg(tokens.danger_badge_bg())
                                                    .text_xs()
                                                    .text_color(tokens.danger_badge_fg())
                                                    .cursor_pointer()
                                                    .on_mouse_down(
                                                        MouseButton::Left,
                                                        cx.listener(|this, _, _, cx| {
                                                            if let Ok(local) = this
                                                                .controller
                                                                .cuda_modal
                                                                .disconnect_and_cleanup(
                                                                    &this.controller.backend,
                                                                )
                                                            {
                                                                this.controller.compute_mode =
                                                                    local;
                                                            }
                                                            cx.notify();
                                                        }),
                                                    )
                                                    .child("Disconnect & Clean Up Remote Machine"),
                                            )
                                        },
                                    ),
                            )
                            .child(
                                // Live 4-step connection progress banner
                                div()
                                    .flex()
                                    .flex_col()
                                    .gap_1()
                                    .p_3()
                                    .rounded_md()
                                    .bg(tokens.sidebar())
                                    .children(CudaConnectStep::ALL.into_iter().map(|step| {
                                        let state =
                                            crate::cuda_modal::CudaModalController::step_status(
                                                &mode, step,
                                            );
                                        let color = match state {
                                            StepVisualState::Completed => tokens.ocr_badge_fg(),
                                            StepVisualState::Active => tokens.accent(),
                                            StepVisualState::Pending => tokens.text_muted(),
                                        };
                                        div()
                                            .flex()
                                            .flex_row()
                                            .items_center()
                                            .gap_1p5()
                                            .text_xs()
                                            .text_color(color)
                                            .child(match state {
                                                StepVisualState::Completed => vector_icon_element(
                                                    VectorIcon::Check,
                                                    11.5,
                                                    tokens.ocr_badge_fg(),
                                                ),
                                                StepVisualState::Active => vector_icon_element(
                                                    VectorIcon::Waveform,
                                                    11.5,
                                                    tokens.accent(),
                                                ),
                                                StepVisualState::Pending => div()
                                                    .size(px(6.0))
                                                    .rounded_full()
                                                    .border_1()
                                                    .border_color(tokens.text_muted())
                                                    .into_any_element(),
                                            })
                                            .child(step.label())
                                    }))
                                    .when_some(connected_summary, |el, (banner, _)| {
                                        el.child(
                                            div()
                                                .pt_1()
                                                .flex()
                                                .flex_row()
                                                .items_center()
                                                .gap_1p5()
                                                .text_xs()
                                                .text_color(tokens.ocr_badge_fg())
                                                .child(vector_icon_element(
                                                    VectorIcon::Check,
                                                    12.0,
                                                    tokens.ocr_badge_fg(),
                                                ))
                                                .child(banner),
                                        )
                                    }),
                            )
                            .when_some(err_msg, |el, err| {
                                el.child(
                                    div()
                                        .p_2()
                                        .rounded_md()
                                        .bg(tokens.danger_badge_bg())
                                        .text_xs()
                                        .text_color(tokens.danger_badge_fg())
                                        .child(err),
                                )
                            }),
                    )
                    .child(
                        // Path 2: Local Hardware Inference
                        div()
                            .p_4()
                            .rounded_lg()
                            .border_1()
                            .border_color(tokens.border())
                            .bg(tokens.sidebar())
                            .flex()
                            .flex_row()
                            .justify_between()
                            .items_center()
                            .child(
                                div()
                                    .flex()
                                    .flex_col()
                                    .gap_0p5()
                                    .child(
                                        div()
                                            .text_sm()
                                            .text_color(tokens.text_primary())
                                            .child("2. Local Hardware Inference"),
                                    )
                                    .child(
                                        div()
                                            .text_xs()
                                            .text_color(tokens.text_muted())
                                            .child("Run Phonon TTS, PDF preview, and OCR 100% locally offline."),
                                    ),
                            )
                            .child(
                                div()
                                    .id("choose-mac-hardware-btn")
                                    .px_3p5()
                                    .py_2()
                                    .rounded_md()
                                    .border_1()
                                    .border_color(tokens.accent())
                                    .bg(tokens.card())
                                    .text_xs()
                                    .text_color(tokens.accent())
                                    .cursor_pointer()
                                    .on_mouse_down(
                                        MouseButton::Left,
                                        cx.listener(|this, _, window, cx| {
                                            if let Ok(local) = this
                                                .controller
                                                .cuda_modal
                                                .choose_local_hardware(&this.controller.backend)
                                            {
                                                this.controller.compute_mode = local;
                                            }
                                            this.focus_handle.focus(window, cx);
                                            cx.notify();
                                        }),
                                    )
                                    .child(local_button_label),
                            ),
                    ),
            )
            .into_any_element()
    }

    fn render_model_settings_modal(
        &self,
        tokens: &ThemeTokens,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let catalog = self.controller.model_catalog.clone();

        div()
            .id("model-settings-modal-backdrop")
            .absolute()
            .inset_0()
            .flex()
            .items_center()
            .justify_center()
            .bg(tokens.modal_backdrop())
            .child(
                div()
                    .w(px(600.0))
                    .p_6()
                    .rounded_xl()
                    .border_1()
                    .border_color(tokens.border())
                    .bg(tokens.card())
                    .shadow_lg()
                    .flex()
                    .flex_col()
                    .gap_3p5()
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .justify_between()
                            .items_center()
                            .child(
                                div()
                                    .flex()
                                    .flex_row()
                                    .items_center()
                                    .gap_2()
                                    .child(duotone_icon_element(
                                        VectorIcon::Waveform,
                                        18.0,
                                        tokens.accent(),
                                        tokens.foil_gold(),
                                    ))
                                    .child(
                                        div()
                                            .text_lg()
                                            .text_color(tokens.text_primary())
                                            .child("Speech Model & Server Settings"),
                                    ),
                            )
                            .child(
                                chrome_button("close-model-modal", tokens, false)
                                    .flex()
                                    .flex_row()
                                    .items_center()
                                    .gap_1()
                                    .on_mouse_down(
                                        MouseButton::Left,
                                        cx.listener(|this, _, window, cx| {
                                            this.controller.active_modal = ActiveModal::None;
                                            this.focus_handle.focus(window, cx);
                                            cx.notify();
                                        }),
                                    )
                                    .child(vector_icon_element(
                                        VectorIcon::Close,
                                        12.0,
                                        tokens.text_primary(),
                                    ))
                                    .child("Close"),
                            ),
                    )
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .gap_1()
                            .child(
                                div()
                                    .text_xs()
                                    .text_color(tokens.text_muted())
                                    .child("Backend URL (leave empty for local embedded engine)"),
                            )
                            .child(self.model_url_input.clone()),
                    )
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .gap_1()
                            .child(
                                div()
                                    .text_xs()
                                    .text_color(tokens.text_muted())
                                    .child("Model / Package ID"),
                            )
                            .child(self.model_id_input.clone()),
                    )
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .gap_2()
                            .child(
                                div()
                                    .id("apply-model-btn")
                                    .px_3()
                                    .py_1p5()
                                    .rounded_md()
                                    .bg(tokens.primary())
                                    .text_color(tokens.accent_fg())
                                    .text_xs()
                                    .cursor_pointer()
                                    .on_mouse_down(
                                        MouseButton::Left,
                                        cx.listener(|this, _, window, cx| {
                                            let url =
                                                this.model_url_input.read(cx).text().to_string();
                                            let id =
                                                this.model_id_input.read(cx).text().to_string();
                                            let _ = this.controller.apply_model_config(url, id);
                                            this.controller.active_modal = ActiveModal::None;
                                            this.focus_handle.focus(window, cx);
                                            cx.notify();
                                        }),
                                    )
                                    .child("Apply Model"),
                            )
                            .child(
                                chrome_button("list-server-models-btn", tokens, false)
                                    .on_mouse_down(
                                        MouseButton::Left,
                                        cx.listener(|this, _, _, cx| {
                                            let url =
                                                this.model_url_input.read(cx).text().to_string();
                                            let _ = this.controller.refresh_server_models(&url);
                                            cx.notify();
                                        }),
                                    )
                                    .child("List Server Models"),
                            )
                            .child(
                                chrome_button("reset-local-model-btn", tokens, false)
                                    .on_mouse_down(
                                        MouseButton::Left,
                                        cx.listener(|this, _, _, cx| {
                                            let _ = this.controller.reset_model_default();
                                            let defaults = this.controller.model_settings.clone();
                                            this.model_url_input.update(cx, |i, cx| {
                                                i.set_text(defaults.backend_url, None, cx)
                                            });
                                            this.model_id_input.update(cx, |i, cx| {
                                                i.set_text(defaults.model_id, None, cx)
                                            });
                                            cx.notify();
                                        }),
                                    )
                                    .child("Reset to Local Default"),
                            ),
                    )
                    .child(
                        div()
                            .id("model-catalog-scroll")
                            .max_h(px(240.0))
                            .overflow_y_scroll()
                            .flex()
                            .flex_col()
                            .gap_2()
                            .children(catalog.into_iter().enumerate().map(|(idx, item)| {
                                let model_id = item.id.clone();
                                let badge_text = if item.active {
                                    "Active"
                                } else if item.installed {
                                    "Downloaded"
                                } else {
                                    "Download"
                                };
                                let score = if item.run_score == 0 { 90 } else { item.run_score };
                                let fit_label = if item.run_fit.is_empty() {
                                    "Fast".to_string()
                                } else {
                                    item.run_fit.clone()
                                };
                                let release_text = if item.release_date.is_empty() {
                                    "Dec 2025".to_string()
                                } else {
                                    item.release_date.clone()
                                };
                                let (score_bg, score_fg) = if score >= 84 {
                                    (tokens.ocr_badge_bg(), tokens.ocr_badge_fg())
                                } else if score >= 62 {
                                    (tokens.warn_badge_bg(), tokens.warn_badge_fg())
                                } else {
                                    (tokens.danger_badge_bg(), tokens.danger_badge_fg())
                                };

                                div()
                                    .id(("catalog-model", idx))
                                    .p_3()
                                    .rounded_lg()
                                    .border_1()
                                    .border_color(if item.active {
                                        tokens.accent()
                                    } else {
                                        tokens.border()
                                    })
                                    .bg(tokens.sidebar())
                                    .cursor_pointer()
                                    .flex()
                                    .flex_col()
                                    .gap_1p5()
                                    .on_mouse_down(
                                        MouseButton::Left,
                                        cx.listener(move |this, _, _, cx| {
                                            let _ = this.controller.select_catalog_model(&model_id);
                                            let selected_id =
                                                this.controller.model_settings.model_id.clone();
                                            this.model_id_input.update(cx, |i, cx| {
                                                i.set_text(selected_id, None, cx)
                                            });
                                            cx.notify();
                                        }),
                                    )
                                    .child(
                                        div()
                                            .flex()
                                            .flex_row()
                                            .justify_between()
                                            .items_center()
                                            .gap_2p5()
                                            .child(
                                                div()
                                                    .flex()
                                                    .flex_row()
                                                    .items_center()
                                                    .gap_2p5()
                                                    .child(
                                                        // Pre-download Hardware Runnability Score badge right in front of the model
                                                        div()
                                                            .px_2()
                                                            .py_1()
                                                            .rounded_md()
                                                            .bg(score_bg)
                                                            .flex()
                                                            .flex_col()
                                                            .items_center()
                                                            .child(
                                                                div()
                                                                    .text_xs()
                                                                    .font_weight(gpui::FontWeight::BOLD)
                                                                    .text_color(score_fg)
                                                                    .child(format!("{score}/100")),
                                                            )
                                                            .child(
                                                                div()
                                                                    .text_size(px(10.0))
                                                                    .text_color(score_fg)
                                                                    .child(fit_label),
                                                            ),
                                                    )
                                                    .child(
                                                        div()
                                                            .flex()
                                                            .flex_col()
                                                            .gap_0p5()
                                                            .child(
                                                                div()
                                                                    .text_sm()
                                                                    .text_color(tokens.text_primary())
                                                                    .child(format!(
                                                                        "{} (~{} MB)",
                                                                        item.name, item.size_mb
                                                                    )),
                                                            )
                                                            .child(
                                                                div()
                                                                    .text_xs()
                                                                    .text_color(tokens.text_muted())
                                                                    .child(format!(
                                                                        "Released {} • {} • {}",
                                                                        release_text,
                                                                        item.family,
                                                                        item.id
                                                                    )),
                                                            ),
                                                    ),
                                            )
                                            .child(
                                                div()
                                                    .px_2()
                                                    .py_0p5()
                                                    .rounded_sm()
                                                    .bg(if item.installed {
                                                        tokens.ocr_badge_bg()
                                                    } else {
                                                        tokens.active_sentence_bg()
                                                    })
                                                    .text_xs()
                                                    .text_color(if item.installed {
                                                        tokens.ocr_badge_fg()
                                                    } else {
                                                        tokens.accent()
                                                    })
                                                    .child(badge_text),
                                            ),
                                    )
                                    .when_some(item.download_progress, |el, prog| {
                                        el.child(
                                            div()
                                                .w_full()
                                                .h(px(4.0))
                                                .rounded_full()
                                                .bg(tokens.card())
                                                .child(
                                                    div()
                                                        .h_full()
                                                        .w(relative(prog.clamp(0.0, 1.0)))
                                                        .rounded_full()
                                                        .bg(tokens.progress_accent()),
                                                ),
                                        )
                                    })
                            })),
                    ),
            )
            .into_any_element()
    }

    fn render_wav_export_modal(
        &self,
        tokens: &ThemeTokens,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let export = self.controller.wav_export.clone();
        let banner = self.controller.status_banner.clone();

        div()
            .id("wav-export-modal-backdrop")
            .absolute()
            .inset_0()
            .flex()
            .items_center()
            .justify_center()
            .bg(tokens.modal_backdrop())
            .child(
                div()
                    .w(px(500.0))
                    .p_6()
                    .rounded_xl()
                    .border_1()
                    .border_color(tokens.border())
                    .bg(tokens.card())
                    .shadow_lg()
                    .flex()
                    .flex_col()
                    .gap_4()
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .justify_between()
                            .items_center()
                            .child(
                                div()
                                    .flex()
                                    .flex_row()
                                    .items_center()
                                    .gap_2()
                                    .child(duotone_icon_element(
                                        VectorIcon::ExportWave,
                                        18.0,
                                        tokens.accent(),
                                        tokens.foil_gold(),
                                    ))
                                    .child(
                                        div()
                                            .text_lg()
                                            .text_color(tokens.text_primary())
                                            .child("Export Section Audio (.wav)"),
                                    ),
                            )
                            .child(
                                chrome_button("close-wav-modal", tokens, false)
                                    .flex()
                                    .flex_row()
                                    .items_center()
                                    .gap_1()
                                    .on_mouse_down(
                                        MouseButton::Left,
                                        cx.listener(|this, _, window, cx| {
                                            this.controller.active_modal = ActiveModal::None;
                                            this.focus_handle.focus(window, cx);
                                            cx.notify();
                                        }),
                                    )
                                    .child(vector_icon_element(
                                        VectorIcon::Close,
                                        12.0,
                                        tokens.text_primary(),
                                    ))
                                    .child("Close"),
                            ),
                    )
                    .when_some(export, |el, prog| {
                        let frac = if prog.total_chunks > 0 {
                            (prog.done_chunks as f32 / prog.total_chunks as f32).clamp(0.0, 1.0)
                        } else {
                            0.0
                        };
                        el.child(
                            div()
                                .flex()
                                .flex_col()
                                .gap_2()
                                .p_3()
                                .rounded_lg()
                                .bg(tokens.sidebar())
                                .child(
                                    div()
                                        .flex()
                                        .flex_row()
                                        .justify_between()
                                        .items_center()
                                        .child(
                                            div()
                                                .text_xs()
                                                .text_color(tokens.text_primary())
                                                .child(format!(
                                                    "Synthesizing sentences: [{} / {}]",
                                                    prog.done_chunks, prog.total_chunks
                                                )),
                                        )
                                        .child(render_radial_progress(frac, 34.0, tokens)),
                                )
                                .child(
                                    div()
                                        .w_full()
                                        .h(px(6.0))
                                        .rounded_full()
                                        .bg(tokens.card())
                                        .child(
                                            div()
                                                .h_full()
                                                .w(relative(frac))
                                                .rounded_full()
                                                .bg(tokens.progress_accent()),
                                        ),
                                )
                                .child(
                                    div()
                                        .text_xs()
                                        .text_color(if prog.finished {
                                            tokens.ocr_badge_fg()
                                        } else {
                                            tokens.text_muted()
                                        })
                                        .child(if prog.finished {
                                            format!(
                                                "WAV export complete: {}",
                                                prog.target_path.display()
                                            )
                                        } else {
                                            format!(
                                                "Writing 24 kHz mono PCM to {}…",
                                                prog.target_path.display()
                                            )
                                        }),
                                ),
                        )
                    })
                    .when_some(banner, |el, err| {
                        el.child(
                            div()
                                .p_3()
                                .rounded_md()
                                .bg(tokens.danger_badge_bg())
                                .text_xs()
                                .text_color(tokens.danger_badge_fg())
                                .child(err),
                        )
                    })
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .justify_end()
                            .gap_2()
                            .child(
                                div()
                                    .id("choose-wav-dest-btn")
                                    .px_3()
                                    .py_1p5()
                                    .rounded_md()
                                    .bg(tokens.primary())
                                    .text_color(tokens.accent_fg())
                                    .text_xs()
                                    .cursor_pointer()
                                    .on_mouse_down(
                                        MouseButton::Left,
                                        cx.listener(|this, _, _, cx| {
                                            this.prompt_export_wav_dialog(cx);
                                        }),
                                    )
                                    .child("Choose Destination…"),
                            ),
                    ),
            )
            .into_any_element()
    }
}

impl Render for PhononReaderApp {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        self.sync_input_themes(cx);
        let reduce_motion = self.reduce_motion_env || cx.reduce_motion();
        if reduce_motion {
            self.controller.apply_reduce_motion(true);
        }
        let tokens = self.controller.theme.palette();
        let phase_secs = self.anim_phase_secs(cx);

        // Drive VSync-locked 60fps animation during active playback, buffering, launch intro,
        // open modals, or Welcome Studio sculpture; settle into low-overhead ambient drift otherwise.
        let high_fps_active = self.controller.intro.is_active()
            || matches!(
                self.controller.playback.status,
                PlaybackStatus::Speaking | PlaybackStatus::Buffering
            )
            || self.controller.cuda_modal.is_open
            || self.controller.compute_mode.is_connecting()
            || self.controller.active_modal != ActiveModal::None
            || self.controller.current_doc.is_none();
        if !reduce_motion && high_fps_active {
            window.request_animation_frame();
        }

        // 10-second startup launch intro cover screen (static settled frame or bypassed when reduce_motion is active)
        if self.controller.intro.is_active() {
            let readiness = self.controller.engine_readiness();
            let now = Instant::now();
            return div()
                .size_full()
                .track_focus(&self.focus_handle(cx))
                .on_action(cx.listener(Self::on_escape_action))
                .on_action(cx.listener(Self::on_quit_action))
                .on_action(cx.listener(Self::on_close_window_action))
                .child(render_launch_intro(
                    &self.controller.intro,
                    now,
                    &tokens,
                    &readiness,
                    reduce_motion,
                    cx.listener(|this, _, window, cx| {
                        this.controller.skip_intro();
                        this.focus_handle.focus(window, cx);
                        cx.notify();
                    }),
                ))
                .into_any_element();
        }

        let has_doc = self.controller.current_doc.is_some();
        let header = self.render_top_header(&tokens, cx);

        let main_body: AnyElement = if let (Some(doc), Some(section)) = (
            self.controller.current_doc.clone(),
            self.controller.current_section().cloned(),
        ) {
            let sidebar = self
                .controller
                .sidebar_open
                .then(|| self.render_left_sidebar(&doc, &tokens, phase_secs, cx));
            let center = self.render_center_workspace(&doc, &section, &tokens, phase_secs, cx);
            let queue = self
                .controller
                .queue_open
                .then(|| self.render_right_queue_panel(&section, &tokens, cx));
            let transport = self.render_bottom_transport_bar(&tokens, phase_secs, cx);

            div()
                .relative()
                .flex_1()
                .w_full()
                .flex()
                .flex_col()
                .overflow_hidden()
                .child(
                    div()
                        .flex_1()
                        .w_full()
                        .flex()
                        .flex_row()
                        .overflow_hidden()
                        .when_some(sidebar, |el, sb| el.child(sb))
                        .child(center)
                        .when_some(queue, |el, q| el.child(q)),
                )
                .child(transport)
                .into_any_element()
        } else {
            self.render_welcome_library_view(&tokens, phase_secs, cx)
        };

        let status_banner = self.controller.status_banner.clone();
        let show_cuda_modal = self.controller.cuda_modal.is_open;
        let active_modal = self.controller.active_modal.clone();

        div()
            .id("phonon-app-root")
            .relative()
            .size_full()
            .flex()
            .flex_col()
            .overflow_hidden()
            .bg(tokens.canvas())
            .text_color(tokens.text_primary())
            .track_focus(&self.focus_handle(cx))
            .on_action(cx.listener(Self::on_open_file_action))
            .on_action(cx.listener(Self::on_toggle_bookmark_action))
            .on_action(cx.listener(Self::on_export_wav_action))
            .on_action(cx.listener(Self::on_prev_sentence_action))
            .on_action(cx.listener(Self::on_next_sentence_action))
            .on_action(cx.listener(Self::on_prev_section_action))
            .on_action(cx.listener(Self::on_next_section_action))
            .on_action(cx.listener(Self::on_increase_font_action))
            .on_action(cx.listener(Self::on_decrease_font_action))
            .on_action(cx.listener(Self::on_run_ocr_action))
            .on_action(cx.listener(Self::on_toggle_play_pause_action))
            .on_action(cx.listener(Self::on_escape_action))
            .on_action(cx.listener(Self::on_quit_action))
            .on_action(cx.listener(Self::on_close_window_action))
            .on_drop(cx.listener(|this, external: &ExternalPaths, _, cx| {
                if let Some(first_path) = external.paths().first() {
                    if let Err(err) = this.controller.open_document_path(first_path) {
                        this.controller.status_banner =
                            Some(format!("Failed opening dropped file: {err}"));
                    }
                    cx.notify();
                }
            }))
            .child(
                // Full-bleed living ambient aurora & orbital astrolabe backdrop canvas
                div().absolute().inset_0().child(render_ambient_aurora_canvas(
                    tokens,
                    phase_secs,
                    if has_doc { 0.72 } else { 1.0 },
                )),
            )
            .child(header)
            .when_some(status_banner, |el, msg| {
                if active_modal == ActiveModal::WavExport {
                    el
                } else {
                    el.child(
                        div()
                            .relative()
                            .w_full()
                            .px_4()
                            .py_1p5()
                            .bg(tokens.card_elevated())
                            .border_b_1()
                            .border_color(tokens.border())
                            .flex()
                            .flex_row()
                            .justify_between()
                            .items_center()
                            .child(div().text_xs().text_color(tokens.accent()).child(msg))
                            .child(
                                div()
                                    .id("dismiss-banner-btn")
                                    .text_xs()
                                    .cursor_pointer()
                                    .text_color(tokens.text_muted())
                                    .on_mouse_down(
                                        MouseButton::Left,
                                        cx.listener(|this, _, _, cx| {
                                            this.controller.status_banner = None;
                                            cx.notify();
                                        }),
                                    )
                                    .child("Dismiss"),
                            ),
                    )
                }
            })
            .child(main_body)
            .when(show_cuda_modal, |el| {
                el.child(self.render_cuda_compute_modal(&tokens, phase_secs, cx))
            })
            .when(
                !show_cuda_modal && active_modal == ActiveModal::PaletteStudio,
                |el| el.child(self.render_palette_studio_modal(&tokens, phase_secs, cx)),
            )
            .when(
                !show_cuda_modal && active_modal == ActiveModal::ModelSettings,
                |el| el.child(self.render_model_settings_modal(&tokens, cx)),
            )
            .when(
                !show_cuda_modal && active_modal == ActiveModal::WavExport,
                |el| el.child(self.render_wav_export_modal(&tokens, cx)),
            )
            .into_any_element()
    }
}

fn render_section_block(
    block_idx: usize,
    block: &SectionBlock,
    active_chunk: usize,
    is_speaking: bool,
    typo: crate::theme::ReaderTypography,
    tokens: &ThemeTokens,
    cx: &mut Context<PhononReaderApp>,
) -> AnyElement {
    let sentence_elements = block.chunks.iter().map(|chunk| {
        let idx = chunk.chunk_index;
        let is_active = idx == active_chunk;
        let (font_px, line_px, text_color) = match &block.kind {
            BlockKind::Heading { level } => (
                typo.heading_px(*level),
                typo.heading_line_height_px(*level),
                tokens.text_primary(),
            ),
            BlockKind::Caption => (
                typo.caption_px(),
                (typo.caption_px() * 1.48).round(),
                tokens.text_muted(),
            ),
            _ => (
                typo.body_px(),
                typo.body_line_height_px(),
                tokens.text_primary(),
            ),
        };

        div()
            .id(("sentence-chunk", idx))
            .flex()
            .flex_row()
            .items_stretch()
            .rounded_md()
            .cursor_pointer()
            .when(is_active, |s| s.bg(tokens.active_sentence_bg()))
            .when(!is_active, |s| s.hover(|h| h.bg(tokens.card().alpha(0.75))))
            .on_mouse_down(
                MouseButton::Left,
                cx.listener(move |this, _, _, cx| {
                    let _ = this.controller.click_sentence(idx);
                    cx.notify();
                }),
            )
            .child(
                div().w(px(3.5)).rounded_l_md().when(is_active, |bar| {
                    bar.bg(tokens.active_sentence_bar())
                }),
            )
            .child(
                div()
                    .flex_1()
                    .px_2p5()
                    .py_1()
                    .flex()
                    .flex_row()
                    .items_start()
                    .gap_2()
                    .when(is_active && is_speaking, |el| {
                        el.child(
                            div().pt_1().child(duotone_icon_element(
                                VectorIcon::Waveform,
                                13.0,
                                tokens.accent(),
                                tokens.foil_gold(),
                            )),
                        )
                    })
                    .child(
                        div()
                            .flex_1()
                            .text_size(px(font_px))
                            .line_height(px(line_px))
                            .text_color(text_color)
                            .child(chunk.text.clone()),
                    ),
            )
    });

    match &block.kind {
        BlockKind::Heading { .. } => div()
            .id(("block-heading", block_idx))
            .pt_3()
            .flex()
            .flex_col()
            .gap_1()
            .children(sentence_elements)
            .into_any_element(),

        BlockKind::Paragraph => div()
            .id(("block-para", block_idx))
            .flex()
            .flex_col()
            .gap_1()
            .children(sentence_elements)
            .into_any_element(),

        BlockKind::Quote => div()
            .id(("block-quote", block_idx))
            .ml_4()
            .pl_3()
            .py_2()
            .rounded_r_md()
            .border_l_2()
            .border_color(tokens.foil_gold())
            .bg(tokens.quote_bg().alpha(0.92))
            .flex()
            .flex_col()
            .gap_1()
            .children(sentence_elements)
            .into_any_element(),

        BlockKind::ListItem { marker } => div()
            .id(("block-list", block_idx))
            .pl_3()
            .flex()
            .flex_row()
            .items_start()
            .gap_2()
            .child(
                div()
                    .pt_1()
                    .text_size(px(typo.body_px()))
                    .text_color(tokens.accent())
                    .child(marker.clone()),
            )
            .child(
                div()
                    .flex_1()
                    .flex()
                    .flex_col()
                    .gap_1()
                    .children(sentence_elements),
            )
            .into_any_element(),

        BlockKind::Caption => div()
            .id(("block-caption", block_idx))
            .px_3()
            .py_1p5()
            .rounded_md()
            .bg(tokens.sidebar().alpha(0.88))
            .flex()
            .flex_col()
            .gap_1()
            .children(sentence_elements)
            .into_any_element(),

        BlockKind::Ocr => div()
            .id(("block-ocr", block_idx))
            .p_3()
            .rounded_lg()
            .border_1()
            .border_color(tokens.ocr_badge_fg())
            .bg(tokens.card().alpha(0.92))
            .flex()
            .flex_col()
            .gap_1p5()
            .child(
                div()
                    .flex()
                    .flex_row()
                    .items_center()
                    .gap_1p5()
                    .child(duotone_icon_element(
                        VectorIcon::OcrPrism,
                        13.0,
                        tokens.ocr_badge_fg(),
                        tokens.accent(),
                    ))
                    .child(
                        div()
                            .px_2()
                            .py_0p5()
                            .rounded_sm()
                            .bg(tokens.ocr_badge_bg())
                            .text_xs()
                            .text_color(tokens.ocr_badge_fg())
                            .child("OFFLINE OCR RECOVERED"),
                    ),
            )
            .children(sentence_elements)
            .into_any_element(),
    }
}

fn chrome_button(
    id: &'static str,
    tokens: &ThemeTokens,
    active: bool,
) -> gpui::Stateful<gpui::Div> {
    div()
        .id(id)
        .px_2p5()
        .py_1()
        .rounded_md()
        .border_1()
        .text_xs()
        .cursor_pointer()
        .when(active, |s| {
            s.bg(tokens.active_sentence_bg())
                .border_color(tokens.accent())
                .text_color(tokens.accent())
        })
        .when(!active, |s| {
            s.bg(tokens.card())
                .border_color(tokens.border())
                .text_color(tokens.text_primary())
                .hover(|h| h.border_color(tokens.accent()))
        })
}

fn truncate_preview(text: &str, max_chars: usize) -> String {
    let mut chars = text.chars();
    let head: String = chars.by_ref().take(max_chars).collect();
    if chars.next().is_some() {
        format!("{head}…")
    } else {
        head
    }
}

use std::sync::Arc;

use anyhow::Result;

use crate::backend::{ComputeMode, CudaConnectStep, ReaderBackendHandle};

#[derive(Debug, Clone)]
pub struct CudaModalController {
    pub is_macos: bool,
    pub cuda_prompt_answered: bool,
    pub is_open: bool,
    pub address_input: String,
    pub last_error: Option<String>,
}

impl CudaModalController {
    pub fn new(is_macos: bool) -> Self {
        Self::with_prompt_dismissed(is_macos, false)
    }

    pub fn with_prompt_dismissed(is_macos: bool, prompt_dismissed: bool) -> Self {
        Self {
            is_macos,
            cuda_prompt_answered: prompt_dismissed,
            is_open: false,
            address_input: String::new(),
            last_error: None,
        }
    }

    pub fn for_host_platform() -> Self {
        Self::new(cfg!(target_os = "macos"))
    }

    /// Triggered once interactive workspace becomes visible (after launch intro completes or is bypassed).
    /// On macOS, automatically asks whether the user has access to a CUDA machine on first run.
    pub fn maybe_prompt_on_first_interactive_frame(&mut self) -> bool {
        if self.is_macos && !self.cuda_prompt_answered && !self.is_open {
            self.is_open = true;
            return true;
        }
        false
    }

    pub fn open_modal(&mut self) {
        self.is_open = true;
        self.last_error = None;
    }

    pub fn close_modal(&mut self) {
        self.is_open = false;
        self.cuda_prompt_answered = true;
        self.last_error = None;
    }

    pub fn dismiss_modal(&mut self, backend: &Arc<dyn ReaderBackendHandle>) -> Result<()> {
        self.close_modal();
        backend.set_cuda_prompt_dismissed(true)
    }

    pub fn set_address_input(&mut self, value: impl Into<String>) {
        self.address_input = value.into();
    }

    /// Path 2: "No CUDA — Use This Mac's Hardware" (or local hardware on Linux).
    pub fn choose_local_hardware(
        &mut self,
        backend: &Arc<dyn ReaderBackendHandle>,
    ) -> Result<ComputeMode> {
        let mode = backend.select_local_hardware()?;
        self.cuda_prompt_answered = true;
        self.is_open = false;
        self.last_error = None;
        Ok(mode)
    }

    /// Path 1: "Connect Remote CUDA Machine (VS Code Server-style SSH or URL)".
    pub fn start_remote_connection(
        &mut self,
        backend: &Arc<dyn ReaderBackendHandle>,
    ) -> Result<ComputeMode> {
        match backend.begin_remote_cuda_connect(&self.address_input) {
            Ok(mode) => {
                self.cuda_prompt_answered = true;
                self.last_error = None;
                Ok(mode)
            }
            Err(err) => {
                self.last_error = Some(err.to_string());
                Err(err)
            }
        }
    }

    /// Advances an in-flight 4-step remote SSH / CUDA verification / ephemeral server / tunnel connection.
    pub fn poll_connection_step(
        &mut self,
        backend: &Arc<dyn ReaderBackendHandle>,
    ) -> Result<ComputeMode> {
        let mode = backend.advance_remote_cuda_connect()?;
        if let ComputeMode::ConnectionFailed { error, .. } = &mode {
            self.last_error = Some(error.clone());
        }
        Ok(mode)
    }

    /// Disconnects active SSH tunnel, cleans up the ephemeral server on the remote CUDA host,
    /// and restores local hardware inference.
    pub fn disconnect_and_cleanup(
        &mut self,
        backend: &Arc<dyn ReaderBackendHandle>,
    ) -> Result<ComputeMode> {
        let mode = backend.disconnect_and_cleanup_remote_cuda()?;
        self.cuda_prompt_answered = true;
        self.last_error = None;
        Ok(mode)
    }

    pub fn step_status(current: &ComputeMode, step: CudaConnectStep) -> StepVisualState {
        match current {
            ComputeMode::ConnectingRemote {
                step: active_step, ..
            } => {
                if step.number() < active_step.number() {
                    StepVisualState::Completed
                } else if step == *active_step {
                    StepVisualState::Active
                } else {
                    StepVisualState::Pending
                }
            }
            ComputeMode::ConnectedCudaSsh { .. } | ComputeMode::ConnectedRemoteUrl { .. } => {
                StepVisualState::Completed
            }
            _ => StepVisualState::Pending,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StepVisualState {
    Pending,
    Active,
    Completed,
}

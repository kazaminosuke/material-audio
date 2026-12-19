// SPDX-License-Identifier: GPL-3.0-or-later

//! What the models can run on: the graphics cards there are, and the
//! processor.

use llama_cpp_2::{
    LlamaBackendDeviceType, LogOptions, list_llama_ggml_backend_devices, send_logs_to_tracing,
};
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Device {
    /// the graphics card if it has the room, else the processor
    #[default]
    Auto,
    Cpu,
    Gpu,
}

#[derive(Clone, Debug, Serialize)]
pub struct Card {
    pub name: String,
    /// in bytes
    pub memory: usize,
    pub free: usize,
    pub integrated: bool,
    /// its place among ggml's devices
    #[serde(skip)]
    pub index: usize,
}

/// llama.cpp has a great deal to say, to standard error
pub fn hush() {
    if std::env::var_os("SWIFTIFY_AI_LOG").is_none() {
        send_logs_to_tracing(LogOptions::default().with_logs_enabled(false));
    }
}

/// the best first
pub fn cards() -> Vec<Card> {
    let mut cards: Vec<Card> = list_llama_ggml_backend_devices()
        .into_iter()
        .filter_map(|device| {
            let integrated = match device.device_type {
                LlamaBackendDeviceType::Gpu => false,
                LlamaBackendDeviceType::IntegratedGpu => true,
                _ => return None,
            };
            // Software Vulkan renderers are processors by another name
            let lower = device.description.to_ascii_lowercase();
            (!(lower.contains("llvmpipe")
                || lower.contains("lavapipe")
                || lower.contains("swiftshader")))
                .then_some(Card {
                    name: device.description,
                    memory: device.memory_total,
                    free: device.memory_free,
                    integrated,
                    index: device.index,
                })
        })
        .collect();
    cards.sort_by_key(|card| (card.integrated, std::cmp::Reverse(card.free)));
    cards
}

/// where a model that needs `room` bytes would run: a card, or none for the
/// processor
pub fn place(device: Device, room: usize) -> Result<Option<Card>, String> {
    placement(device, room).map(|p| p.card)
}

#[derive(Debug)]
pub struct Placement {
    pub card: Option<Card>,
    /// Only an automatic decision to use the CPU has a fallback reason.
    pub fallback: Option<&'static str>,
}

pub fn placement(device: Device, room: usize) -> Result<Placement, String> {
    // CPU-only requests must not initialize a device just to ignore it.
    choose(
        device,
        room,
        if device == Device::Cpu {
            vec![]
        } else {
            cards()
        },
    )
}

fn choose(device: Device, room: usize, cards: Vec<Card>) -> Result<Placement, String> {
    let cpu = |fallback| Placement {
        card: None,
        fallback,
    };
    let gpu = |card| Placement {
        card: Some(card),
        fallback: None,
    };
    match device {
        Device::Cpu => Ok(cpu(None)),
        Device::Gpu => cards
            .into_iter()
            .next()
            .map(gpu)
            .ok_or_else(|| "no-gpu".to_owned()),
        Device::Auto => {
            let reason = if cards.is_empty() {
                "no-gpu"
            } else if cards.iter().all(|card| card.integrated) {
                "integrated-only"
            } else {
                "low-vram"
            };
            Ok(cards
                .into_iter()
                .find(|card| !card.integrated && card.free > room)
                .map(gpu)
                .unwrap_or_else(|| cpu(Some(reason))))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn card(free: usize, integrated: bool) -> Card {
        Card {
            name: String::new(),
            memory: 4096,
            free,
            integrated,
            index: 1,
        }
    }

    #[test]
    fn forced_gpu_never_silently_uses_cpu() {
        assert_eq!(choose(Device::Gpu, 1024, vec![]).unwrap_err(), "no-gpu");
        let gpu = choose(Device::Gpu, 1024, vec![card(2048, true)]).unwrap();
        assert!(gpu.card.is_some() && gpu.fallback.is_none());
        let cpu = choose(Device::Cpu, 1024, vec![card(2048, false)]).unwrap();
        assert!(cpu.card.is_none() && cpu.fallback.is_none());
    }

    #[test]
    fn automatic_cpu_explains_only_its_actual_reason() {
        for (cards, reason) in [
            (vec![], "no-gpu"),
            (vec![card(2048, true)], "integrated-only"),
            (vec![card(1024, false), card(2048, true)], "low-vram"),
        ] {
            let place = choose(Device::Auto, 1024, cards).unwrap();
            assert!(place.card.is_none());
            assert_eq!(place.fallback, Some(reason));
        }
        let gpu = choose(Device::Auto, 1024, vec![card(1025, false)]).unwrap();
        assert!(gpu.card.is_some() && gpu.fallback.is_none());
    }
}

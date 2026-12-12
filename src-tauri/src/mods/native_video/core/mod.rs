//! 平台无关原生视频核心：渲染执行计划、90 kHz 源节奏、时钟快照、成本与显存预算、双模式入口与统一调度器。

pub mod budget;
pub mod clock;
pub mod frame_generation;
pub mod ingress;
pub mod render_plan;
pub mod scheduler;
pub mod source_descriptor;

#[cfg(test)]
mod tests;

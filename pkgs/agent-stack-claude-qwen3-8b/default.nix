# agent-stack-claude-qwen3-8b — Claude Code on Qwen3 8B, the model and
# its gateway carried in the stack:
#
#   claude-qwen3-8b-gateway     # serve the carried model; leave it running
#   claude-qwen3-8b             # in another terminal: Claude Code on it
#
# One package on every system, so the command a user types does not
# depend on their machine. On Apple silicon it carries Qwen3 8B in MLX,
# 4-bit, served by oMLX, which runs it on Metal; elsewhere Qwen3 8B in
# GGUF, Q4_K_M, served by llama.cpp. Both are about 5 GB, both have a
# 40,960-token context, the smallest Claude Code works in (see
# docs/guides/run-hugging-face-models.md).
#
# Written by hand: import writes the model packages, not stacks.
{
  stdenv,
  mkAgentStack,
  llmAgentsPkgsFor,
  agent-gateway-omlx,
  agent-gateway-llama-cpp,
  agent-model-qwen-qwen3-8b-mlx-4bit,
  agent-model-qwen-qwen3-8b-gguf-q4-k-m,
}:

let
  mlx = stdenv.hostPlatform.isDarwin && stdenv.hostPlatform.isAarch64;
  model = if mlx then agent-model-qwen-qwen3-8b-mlx-4bit else agent-model-qwen-qwen3-8b-gguf-q4-k-m;
in
mkAgentStack {
  name = "claude-qwen3-8b";
  harness = (llmAgentsPkgsFor stdenv.hostPlatform.system).llm-agents.claude-code;
  models = [ model ];
  gateway = if mlx then agent-gateway-omlx else agent-gateway-llama-cpp;
  modelRoles.default = model.passthru.agentModel.name;
}

# agent-gateway-llama-cpp-cuda — agent-gateway-llama-cpp with llama.cpp
# built with CUDA, for Linux machines with an NVIDIA GPU. The same
# command, agent-gateway-llama-cpp, and the same contract; describe
# reports "acceleration": ["cuda"] and the two Linux platforms.
#
# llama-server offloads to the GPU when the NVIDIA driver is there
# (/run/opengl-driver/lib on NixOS; elsewhere, see the guide), and runs
# on the CPU when it is not.
{ agent-gateway-llama-cpp }:

agent-gateway-llama-cpp.override { cudaSupport = true; }

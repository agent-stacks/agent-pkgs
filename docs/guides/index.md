# Guides

Task-oriented walkthroughs to create agent-plugins and agent stacks.

New here? Start with
[create-agent-stack.md](create-agent-stack.md). It builds and runs a
stack from plugins already packaged in this repo, so there is nothing
to import first.

## The workflow

A stack is built in three steps:

1. **Create agent-plugin packages.** Pin an upstream skills repository
   and build it into the canonical spec layout —
   [create-agent-plugin.md](create-agent-plugin.md). Many public skill
   examples are in this repo, under `pkgs/`, so you can skip this step
   if you want to use a pre-existing plugin package. Private plugin
   packages should be maintained in your own repository.
2. **Create an agent-stack package.** Compose a harness package with
   the agent-plugins from step 1 —
   [create-agent-stack.md](create-agent-stack.md). Stacks are
   typically defined in a repository of your own, over plugins from
   this repo, from yours, or from both.
3. **Use the agent stack.** Run its launcher, which stages the
   plugins into the shape that harness expects —
   [create-agent-stack.md](create-agent-stack.md#4-run-it).

| Guide | What it walks through |
| ----- | --------------------- |
| [create-agent-plugin.md](create-agent-plugin.md) | Create an agent-plugin package from an existing skills repository |
| [create-agent-stack.md](create-agent-stack.md) | Create and use an agent-stack with harness and agent-plugins packages |
| [run-hugging-face-models.md](run-hugging-face-models.md) | Run an agent on a local model: one a stack carries, or one downloaded with `hf download`, served by a model gateway |
| [route-models-through-a-router.md](route-models-through-a-router.md) | Name models by role through a router, `agent-gateway-litellm`, so a role moves to another model with a change to the router's config alone |

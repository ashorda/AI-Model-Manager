# vLLM + Open WebUI

This folder contains helper scripts to create:

- a local `vLLM` backend container
- and then refresh a shared `Open WebUI` container so all vLLM models appear in one frontend

Files:

- `E:\document\Playground\vllm-openwebui\create-vllm-openwebui.ps1`
- `E:\document\Playground\vllm-openwebui\quick-create-vllm-openwebui.ps1`
- `E:\document\Playground\vllm-openwebui\quick-create-vllm-openwebui-gui.ps1`
- `E:\document\Playground\vllm-openwebui\quick-create-vllm-openwebui-gui.bat`

Recommended entry:

- double-click `E:\document\Playground\vllm-openwebui\quick-create-vllm-openwebui-gui.bat`

What the GUI does:

- asks for a model folder and a vLLM API port
- auto-generates a non-conflicting backend name
- checks whether the model folder looks like a vLLM-compatible model
- if you point it at a Hugging Face cache root, it will try to auto-locate a usable `snapshots\...` folder
- creates only the new `vLLM` backend container
- refreshes the shared `open-webui` container on port `3000`
- opens the shared frontend after creation
- stops early with a clear error if Docker Desktop / Docker daemon is not running

Important:

- the default backend image is `vllm/vllm-openai:latest-cu130`
- the shared frontend container name is `open-webui`
- the shared frontend port is `3000`
- this tool expects a vLLM-compatible model folder, usually with a root `config.json` or `params.json`
- the current local `Z-Image` / `Z-Image-Turbo` folders are not vLLM models; they are for `diffusers`

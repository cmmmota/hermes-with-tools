# Hermes with Tools 🛠️

A custom Docker image for [nousresearch/hermes-agent](https://hub.docker.com/r/nousresearch/hermes-agent) equipped with essential command-line tools for automation, cluster management, and repository interaction.

## Features

This image extends the base Hermes Agent image with the following tools:

- **`kubectl`**: The Kubernetes command-line tool, used for communicating with a Kubernetes cluster's control plane.
- **`gh`**: The GitHub CLI, providing a command-line interface for GitHub features like issues, pull requests, and GitHub Actions.
- **`gt`**: [gitea-cli](https://gitea.com/gitea/cli), Gitea's official CLI, for the self-hosted Gitea. It authenticates from `GITEA_TOKEN` and `GITEA_INSTANCE_URL`, and `gt auth git-credential` serves git's HTTPS credentials from the same token.
- **`jq`**: A lightweight and flexible command-line JSON processor, perfect for parsing and manipulating API responses.
- **`openscad`**: Script-based 3D CAD. Headless PNG export works via `xvfb-run -a openscad --render -o view.png model.scad` (Xvfb display + Mesa CPU rasterization, no GPU). The default Xvfb screen is 1280x1024; for larger `--imgsize` exports pass `--serverargs='-screen 0 WxHx24'` to `xvfb-run`.
- **`caldav`**: A Python CalDAV client library, pre-installed in the agent's virtual environment.
- **`uv`**, **`uvx`**: Hermes' pinned copies of the Python package manager, put on `PATH` for skills that run them directly.
- **`agy`**: Google's [Antigravity CLI](https://antigravity.google/product/antigravity-cli), installed from Google's per-arch release manifest with sha512 verification (no pinned release channel; it self-updates on run). Sign in once with `agy` in the terminal; auth state lives under `$HOME` on the PVC.

## Base Image

The image is built on top of:
`nousresearch/hermes-agent`

## CI/CD

This repository uses Gitea Actions to automatically build and push the Docker image to the Gitea container registry whenever the `Dockerfile` or the build workflow is updated on the `main` branch, or when the workflow is run manually.

**Image Registry:** `gitea.bcdhome.net/bcdhome/hermes-with-tools`

### Tags

Image versions follow the base `nousresearch/hermes-agent` tag in the `Dockerfile`:

| Tag | Example | Behaviour |
| --- | --- | --- |
| `<base>` | `v0.22.7` | Newest build on that base version. Moves if the `Dockerfile` changes without a base bump. |
| `<base>-<sha>` | `v0.22.7-af81a39` | Immutable. Pins one exact build. |
| `<sha>` | `af81a39` | Immutable. Short commit SHA. |
| `latest`, `main` | | Newest build from `main`. |

## Usage

You can use this image in your Kubernetes deployments or run it locally. The
registry requires sign-in, so log in first with a Gitea token that has the
`read:package` scope:

```bash
docker login gitea.bcdhome.net
docker pull gitea.bcdhome.net/bcdhome/hermes-with-tools:latest
```

### Local Testing

To run the container locally and verify the tools are installed:

```bash
docker run --rm -it gitea.bcdhome.net/bcdhome/hermes-with-tools:latest bash
kubectl version --client
gh --version
gt version
jq --version
uv --version
agy --version
printf 'cube(10);' > /tmp/t.scad && xvfb-run -a openscad --render --imgsize=800,600 -o /tmp/t.png /tmp/t.scad && stat -c%s /tmp/t.png
/opt/hermes/.venv/bin/python3 -c "import caldav; print('caldav version:', caldav.__version__)"
```

## License

This project is licensed under the [Apache License 2.0](LICENSE).

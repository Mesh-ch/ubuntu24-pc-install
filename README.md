# ubuntu24-pc-install

Post-install setup for Ubuntu 24.04 PCs that run the Mesh-ch libraries
(mesh_calibration, mesh_builder_ladders, mesh_builder_demo, mesh_motion_planning_core,
mesh_urdf, rebar_reconstruction_core).

```bash
sudo ./mesh_install.sh            # developer PC (default, --full)
sudo ./mesh_install.sh --minimal  # developer PC, smaller package set
sudo ./mesh_install.sh --field    # PC deployed at a customer site
```

| | `--full` / `--minimal` | `--field` |
|---|---|---|
| Docker, pixi | yes | yes |
| uv, Bun, Node, Chrome, VS Code | yes | no |
| SSH key for the private Mesh-ch repos | generated, add it to your GitHub account | no (field PCs never build from GitHub) |
| Tailscale, TeamViewer Host | no | yes |
| SSH server | default config | key-only, no root login (applied only once `~/.ssh/authorized_keys` has a key) |

System ROS 2 Jazzy is **off by default** (`--ros` to add it): the libraries get ROS from pixi
(robostack-jazzy), and a sourced `/opt/ros` leaks into pixi environments.

The script prints the remaining manual steps at the end (GitHub key on dev PCs;
`tailscale up`, TeamViewer assignment and a reboot on field PCs).

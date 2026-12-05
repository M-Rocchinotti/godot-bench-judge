extends Node
## Settings of the demo scene. An autoload, so Bench Judge configs can
## override them: {"autoloads": {"DemoSettings": {"grid_size": 16}}}.

## Meshes per side of the grid (grid_size * grid_size meshes).
var grid_size: int = 24
## Directional light shadows.
var shadows: bool = true
## Spin every mesh each frame (CPU work per mesh).
var spin: bool = true

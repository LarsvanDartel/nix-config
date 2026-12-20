# _pin-rev — a tack pin's locked commit, the tag of an image its repository's CI pushes; a fetch pin's input is only a path.
name: (builtins.fromJSON (builtins.readFile ../../../../.tack/pins.lock.json)).${name}.rev

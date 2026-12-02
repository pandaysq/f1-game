class_name SceneQuery
extends RefCounted
## Small scene-tree helpers shared by main.gd and the wet-weather look.


static func first(root: Node, class_text: String) -> Node:
	if root.is_class(class_text):
		return root
	for child in root.get_children():
		var found := first(child, class_text)
		if found != null:
			return found
	return null


static func all(root: Node, class_text: String) -> Array[Node]:
	var out: Array[Node] = []
	if root.is_class(class_text):
		out.append(root)
	for child in root.get_children():
		out.append_array(all(child, class_text))
	return out

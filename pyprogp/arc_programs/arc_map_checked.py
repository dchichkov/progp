def arc_map_checked(callback, items):
    def walk(self, index, results):
        if index < len(items):
            result = callback(items[index])
            return self(self, index + 1, append(results, result))
        return results
    return walk(walk, 0, [])

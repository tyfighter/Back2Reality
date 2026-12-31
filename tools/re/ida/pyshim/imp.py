# shim: Python 3.12+ dropped imp; IDAPython 8.3 only uses it for Python processor modules
import importlib.util
def find_module(name, path=None):
    spec = importlib.util.find_spec(name) if path is None else importlib.machinery.PathFinder.find_spec(name, path)
    if spec is None: raise ImportError(name)
    return None, spec.origin, spec
def load_module(name, fp, pathname, spec):
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m); return m
def reload(m):
    return importlib.reload(m)

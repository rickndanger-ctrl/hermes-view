"""Only the reviewed drawing and interaction methods are eligible for the embedded canvas.
The entry point, imports, and desktop window creation in the source file never run.
"""
import hashlib

def reviewed(data):
    if b'# Colors' in data and b'\ndef main():' in data:
        part=data[data.index(b'# Colors'):data.index(b'\ndef main():')].strip()
        if hashlib.sha256(part).hexdigest()=='7d4e38c91beb9bc5dc87d1cd2005cee4071d07ceebebb40b40ef347b9c08a4d6':
            return 'desktop',part.decode()
    if b'        # Toy state' in data and b'    def run(' in data:
        part=data[data.index(b'        # Toy state'):data.index(b'    def run(')].strip(b'\n')
        if hashlib.sha256(part).hexdigest()=='6405739f4ad1908d2a3d00ec1a95fa2d8f78796da0a93a13c5b8c25b2312cb64':
            body='class SimpleFidgetToy:\n    def __init__(self,canvas):\n        self.canvas=canvas\n        self.root=canvas\n'+part.decode()
            return 'simple',body
    return None,None

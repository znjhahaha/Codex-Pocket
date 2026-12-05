"""Export Android's authoritative glyph trajectories as compact native drawing data.

Run with Python + fonttools, JDK 21 and the Kotlin compiler already in Gradle's
cache (or set KOTLIN_COMPILER_CLASSPATH). Android remains the only motion source.
The checked-in resource needs no Kotlin toolchain on iOS or during packaging.
"""
from pathlib import Path
import json, os, re, subprocess, tempfile
from fontTools.pens.recordingPen import RecordingPen
from fontTools.svgLib.path import parse_path

ROOT = Path(__file__).resolve().parents[2]
KIT = ROOT / 'android/app/src/main/java/dev/codexpocket/app/ui/kit'

def object_source(filename, name):
    text = (KIT / filename).read_text(encoding='utf-8')
    start = text.index('internal object ' + name)
    # Object braces in comments/strings do not affect matching.
    tokens = re.finditer(r'"(?:\\.|[^"\\])*"|/\*[\s\S]*?\*/|//[^\n]*|[{}]', text[start:])
    depth = 0
    for token in tokens:
        if token[0] == '{': depth += 1
        elif token[0] == '}':
            depth -= 1
            if depth == 0: return text[start:start+token.end()]
    raise ValueError(name)

def compiler():
    if os.environ.get('KOTLIN_COMPILER_CLASSPATH'): return os.environ['KOTLIN_COMPILER_CLASSPATH']
    cache = Path(os.environ.get('GRADLE_USER_HOME', Path.home()/'.gradle'))/'caches/modules-2/files-2.1'
    dependencies = [('org.jetbrains.kotlin',n) for n in ['kotlin-compiler-embeddable','kotlin-stdlib','kotlin-script-runtime','kotlin-reflect']]
    dependencies += [('org.jetbrains.kotlinx','kotlinx-coroutines-core-jvm'),('org.jetbrains','annotations')]
    jars=[]
    for group,name in dependencies:
        candidates=sorted((cache/group/name).glob('*/*/*.jar'))
        if not candidates: raise RuntimeError('Missing cached compiler dependency: '+name)
        jars.append(str(candidates[-1]))
    return os.pathsep.join(jars)

def path_data(data):
    pen=RecordingPen(); parse_path(data,pen)
    result=[]
    for op,points in pen.value:
        code={'moveTo':0,'lineTo':1,'curveTo':2,'qCurveTo':3,'closePath':4,'endPath':5}[op]
        result.append([code]+[round(v,6) for xy in points for v in xy])
    return result

def main():
    imports='package dev.codexpocket.app.ui.kit\nimport kotlin.math.*\nimport dev.codexpocket.app.ui.kit.GlyphMotion.*\n'
    # Kotlin does not allow a wildcard import from an object.
    imports=imports.replace('import dev.codexpocket.app.ui.kit.GlyphMotion.*', '\n'.join('import dev.codexpocket.app.ui.kit.GlyphMotion.'+n for n in ['pulse','smooth','window','swing','easeOut']))
    units=[('PocketMotionIcons.kt','GlyphMotion'),('PocketGlyphs.kt','MotionGlyphs'),('PocketIconGlyphs.kt','IconGlyphs'),('PocketToolGlyphs.kt','ToolGlyphs')]
    source=imports+'\n\n'.join(object_source(f,n) for f,n in units)
    cp=compiler()
    with tempfile.TemporaryDirectory(prefix='pocket-glyphs-') as work:
        work=Path(work); kotlin=work/'Trajectories.kt'; kotlin.write_text(source,encoding='utf-8')
        jar=work/'motion.jar'; raw=work/'frames.json'
        subprocess.run(['java','-cp',cp,'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler','-no-stdlib','-no-reflect','-classpath',cp,'-d',str(jar),str(kotlin),str(ROOT/'scripts/apple/GlyphExport.kt')],check=True)
        subprocess.run(['java','-cp',str(jar)+os.pathsep+cp,'dev.codexpocket.app.ui.kit.GlyphExportKt',str(raw)],check=True)
        trajectories=json.loads(raw.read_text(encoding='utf-8'))
    paths=[]; path_ids={}; commands=[]; command_ids={}; frames={}
    operations={'save':0,'restore':1,'rotate':2,'move':3,'stretch':4,'path':5,'line':6,'circle':7,'arc':8,'rect':9}
    for name,sequence in trajectories.items():
        frames[name]=[]
        for frame in sequence:
            indices=[]
            for op in frame:
                if op[0]=='path':
                    data=op[1]
                    if data not in path_ids: path_ids[data]=len(paths); paths.append(path_data(data))
                    op[1]=path_ids[data]
                command=[operations[op[0]]]+[int(v) if isinstance(v,bool) else round(v,5) if isinstance(v,float) else v for v in op[1:]]
                key=tuple(command)
                if key not in command_ids: command_ids[key]=len(commands); commands.append(command)
                indices.append(command_ids[key])
            frames[name].append(indices)
    result={'steps':120,'paths':paths,'commands':commands,'frames':frames}
    target=ROOT/'apple/ios/Resources/PocketGlyphMotion.json'
    target.write_text(json.dumps(result,separators=(',',':'))+'\n',encoding='utf-8')
    print(f'Exported {len(frames)} Android trajectories, {len(paths)} paths, {target.stat().st_size:,} bytes')

if __name__=='__main__': main()

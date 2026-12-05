package dev.codexpocket.app.ui.kit

import java.io.File
import kotlin.math.*

// Executes the actual Android trajectories against a vector-command recorder.
// No Android UI or raster rendering is involved in the generated iOS resource.
internal class ImageVector(val name: String)
internal fun interface MotionGlyph { fun GlyphScope.draw(t: Float) }
internal class GlyphScope {
    val commands = mutableListOf<List<Any>>()
    private fun emit(vararg values: Any) { commands.add(values.toList()) }
    fun line(x1: Float, y1: Float, x2: Float, y2: Float, alpha: Float = 1f) = emit("line",x1,y1,x2,y2,alpha)
    fun path(data: String, alpha: Float = 1f, filled: Boolean = false) = emit("path",data,alpha,filled,1f)
    fun trim(data: String, fraction: Float, alpha: Float = 1f) { if (fraction > 0f) emit("path",data,alpha,false,fraction.coerceIn(0f,1f)) }
    fun circle(cx: Float, cy: Float, radius: Float, alpha: Float = 1f, filled: Boolean = false) = emit("circle",cx,cy,radius,alpha,filled)
    fun arc(cx: Float, cy: Float, radius: Float, start: Float, sweep: Float, alpha: Float = 1f) = emit("arc",cx,cy,radius,start,sweep,alpha)
    fun roundRect(x: Float, y: Float, width: Float, height: Float, radius: Float, alpha: Float = 1f, filled: Boolean = false) = emit("rect",x,y,width,height,radius,alpha,filled)
    fun rotate(degrees: Float, px: Float = 12f, py: Float = 12f, block: () -> Unit) { emit("save"); emit("rotate",degrees,px,py); block(); emit("restore") }
    fun move(dx: Float, dy: Float, block: () -> Unit) { emit("save"); emit("move",dx,dy); block(); emit("restore") }
    fun scale(factor: Float, px: Float = 12f, py: Float = 12f, block: () -> Unit) = stretch(factor,factor,px,py,block)
    fun stretch(x: Float, y: Float, px: Float = 12f, py: Float = 12f, block: () -> Unit) { emit("save"); emit("stretch",x,y,px,py); block(); emit("restore") }
}
private fun json(value: Any): String = when(value) {
    is String -> "\"" + value.replace("\\","\\\\").replace("\"","\\\"") + "\""
    is Iterable<*> -> value.joinToString(",","[","]") { json(it!!) }
    is Map<*,*> -> value.entries.joinToString(",","{","}") { json(it.key!!) + ":" + json(it.value!!) }
    else -> value.toString()
}
fun main(args: Array<String>) {
    val glyphs = linkedMapOf<String,MotionGlyph>()
    glyphs.putAll(IconGlyphs.byName)
    ToolGlyphs.byName.forEach { (name,glyph) -> glyphs["work.$name"] = glyph }
    MotionGlyphs.twoPose.forEach { (name,glyph) -> glyphs["toggle.$name"] = glyph }
    glyphs["toggle.SearchClose"] = MotionGlyph { t ->
        val lens = 1f-GlyphMotion.window(t,0f,.55f); val cross=GlyphMotion.window(t,.3f,1f)
        line(15f-8.5f*cross,15f-8.5f*cross,20.5f-3f*cross,20.5f-3f*cross)
        if(lens>0f) scale(.4f+.6f*lens,10f,10f) { circle(10f,10f,6.5f,lens) }
        if(cross>0f) line(17.5f,6.5f,17.5f-11f*cross,6.5f+11f*cross,cross)
    }
    val frames = glyphs.mapValues { (_,glyph) -> (0..120).map { frame ->
        val pen=GlyphScope(); with(glyph) { pen.draw(frame/120f) }; pen.commands
    } }
    File(args[0]).writeText(json(frames))
}

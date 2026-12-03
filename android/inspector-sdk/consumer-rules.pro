# The separately compiled collector links to these host-side ABI types.
-keep class dev.composeinspect.protocol.** { *; }

# The desktop collector reads this host-assigned View tag ID from its own DEX.
-keep class androidx.compose.ui.R$id {
    public static int inspection_slot_table_set;
}

# Compose types linked by the collector and its bundled ui-tooling-data.
-keep,includedescriptorclasses class androidx.compose.runtime.tooling.** { *; }
-keep,includedescriptorclasses class androidx.compose.foundation.gestures.Orientation { *; }
-keep,includedescriptorclasses class androidx.compose.foundation.lazy.**Lazy*Info { *; }
-keep,includedescriptorclasses class androidx.compose.foundation.lazy.**Lazy*State { *; }
-keep,includedescriptorclasses class androidx.compose.ui.geometry.Offset { *; }
-keep,includedescriptorclasses class androidx.compose.ui.geometry.Size { *; }
-keep,includedescriptorclasses class androidx.compose.ui.graphics.*Path* { *; }
-keep,includedescriptorclasses class androidx.compose.ui.graphics.BlendMode { *; }
-keep,includedescriptorclasses class androidx.compose.ui.graphics.Color* { *; }
-keep,includedescriptorclasses class androidx.compose.ui.graphics.CompositingStrategy* { *; }
-keep,includedescriptorclasses class androidx.compose.ui.graphics.Outline* { *; }
-keep,includedescriptorclasses class androidx.compose.ui.graphics.Shape { *; }
-keep,includedescriptorclasses class androidx.compose.ui.graphics.TransformOrigin { *; }
-keep,includedescriptorclasses class androidx.compose.ui.layout.LayoutCoordinates* { *; }
-keep,includedescriptorclasses class androidx.compose.ui.layout.LayoutInfo { *; }
-keep,includedescriptorclasses class androidx.compose.ui.node.RootForTest { *; }
-keep,includedescriptorclasses class androidx.compose.ui.platform.InspectableValue* { *; }
-keep,includedescriptorclasses class androidx.compose.ui.platform.ValueElement { *; }
-keep,includedescriptorclasses class androidx.compose.ui.semantics.* { *; }
-keep,includedescriptorclasses class androidx.compose.ui.state.ToggleableState { *; }
-keep,includedescriptorclasses class androidx.compose.ui.text.SpanStyle { *; }
-keep,includedescriptorclasses class androidx.compose.ui.text.TextStyle { *; }
-keep,includedescriptorclasses class androidx.compose.ui.text.font.*FontFamily* { *; }
-keep,includedescriptorclasses class androidx.compose.ui.text.font.FontStyle { *; }
-keep,includedescriptorclasses class androidx.compose.ui.text.font.FontWeight { *; }
-keep,includedescriptorclasses class androidx.compose.ui.text.style.Text* { *; }
-keep,includedescriptorclasses class androidx.compose.ui.unit.* { *; }

# The detail collector reads layout, modifier and shape members by name.
-keep class androidx.compose.ui.platform.AndroidComposeView { *** getRoot*(...); }
-keep class androidx.compose.ui.node.LayoutNode { *** get*(...); }
-keep class androidx.compose.ui.node.NodeCoordinator { *; }
-keep class androidx.compose.ui.layout.ModifierInfo { *; }
-keep class androidx.compose.foundation.shape.* { *; }
-keep class androidx.compose.foundation.BackgroundElement { *; }
-keep class androidx.compose.foundation.layout.Padding* { *; }
-keep class androidx.compose.ui.draw.ShadowGraphicsLayerElement { *; }
-keep class androidx.compose.ui.graphics.*GraphicsLayer* { *; }
-keepnames class androidx.compose.ui.graphics.RectangleShape*

# Compose and the dynamically loaded collector exchange Kotlin callbacks.
-keep interface kotlin.jvm.functions.Function* { *; }
-keep class kotlin.Unit { *; }
-keep class kotlin.Pair { *; }
-keep interface kotlin.sequences.Sequence { *; }
-keep interface kotlin.enums.EnumEntries { *; }
-keep,includedescriptorclasses class kotlin.ranges.IntRange* { *; }
-keep,includedescriptorclasses class kotlin.ranges.IntProgression* { *; }

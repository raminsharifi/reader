package com.phonon.reader.visual

import androidx.compose.ui.tooling.preview.Preview

@Preview(name = "320dp", widthDp = 320, heightDp = 720)
@Preview(name = "384dp", widthDp = 384, heightDp = 800)
@Preview(name = "412dp", widthDp = 412, heightDp = 800)
@Preview(name = "600dp", widthDp = 600, heightDp = 800)
@Preview(name = "840dp", widthDp = 840, heightDp = 960)
@Preview(name = "800x360dp landscape", widthDp = 800, heightDp = 360)
@Preview(name = "384dp font 130pct", widthDp = 384, heightDp = 800, fontScale = 1.3f)
@Preview(name = "384dp font 150pct", widthDp = 384, heightDp = 800, fontScale = 1.5f)
@Preview(name = "320dp font 200pct", widthDp = 320, heightDp = 720, fontScale = 2f)
@Preview(name = "384dp Arabic RTL", widthDp = 384, heightDp = 800, locale = "ar")
@Preview(name = "384dp German font 130pct", widthDp = 384, heightDp = 800, locale = "de", fontScale = 1.3f)
@Target(AnnotationTarget.FUNCTION)
annotation class PhononAdaptivePreviews

## BlogPhotoPick

A simple Linux-native app for viewing photos and preparing them for a blog: rotate, crop, resize and save as jpeg. Reads and prepares pictures in background, so stepping to next or previous photo takes 0 seconds. Automatically selects output size for a picture, given max values. Automatically advances output file names, like cat01.jpg -> cat02.jpg -> cat03.jpg...

![shot1](photopick.png)

This is a port of my older Windows app here: https://github.com/thedeemon/blogsort

### Usage:
Use left mouse button to select area for cropping. Use right button to pick two points of a horizon, then press "Horizon" to rotate the image to make those points lie on one horizontal line.

Keys:

  - L - turn 90° left
  - R - turn 90° right
  - H - fine rotate to make horizon marks lie on one horizontal line
  - C - crop to selected area
  - Esc - clear selection and horizon marks
  - A - auto levels (normalise brightness)
  - "+/-" - make image brighter/darker
  - Z - switch zoom between "fit 100%" and "1:1 output" scales
  - G - save current picture

### Building

This app is written in Swift and uses Swift-Adwaita library for GUI using GTK4 & libadwaita.
https://github.com/makoni/swift-adwaita
See its page for required dependencies.

```
swift build -c release
```
It might work on Mac OS X too, but I haven't tried that.

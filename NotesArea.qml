import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Multi-line description field styled like the kit's TextField. Enter
// submits, Shift+Enter starts a new line, and the field grows up to
// maxLines before it scrolls.
TextArea {
  id: area

  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property int minLines: 2
  property int maxLines: 6

  signal submitted()
  signal escapePressed()
  signal tabPressed()

  readonly property bool _focused: activeFocus
  readonly property bool _hot: hover.hovered
  readonly property var _borderSpec: Border.controlSpec(_focused ? "focus" : (_hot ? "hover-cursor" : "normal"), area.foreground, area.accent)
  readonly property real linePitch: Math.ceil(font.pixelSize * 1.45)

  wrapMode: TextEdit.Wrap
  selectByMouse: true
  textFormat: TextEdit.PlainText
  font.family: Style.font.family
  font.pixelSize: Style.font.body
  color: foreground
  selectionColor: Style.selectionFillFor(foreground, accent)
  selectedTextColor: foreground
  placeholderTextColor: Qt.darker(foreground, 1.6)

  leftPadding: Style.spacing.controlPaddingX + Border.left(_borderSpec)
  rightPadding: Style.spacing.controlPaddingX + Border.right(_borderSpec)
  topPadding: Style.spacing.inputPaddingY + Border.top(_borderSpec)
  bottomPadding: Style.spacing.inputPaddingY + Border.bottom(_borderSpec)

  implicitHeight: Math.min(maxLines * linePitch, Math.max(minLines * linePitch, contentHeight)) + topPadding + bottomPadding
  height: implicitHeight

  background: BorderSurface {
    color: Style.controlFill(area._focused, area._hot, area.foreground, area.accent)
    borderSpec: area._borderSpec
    radius: Style.cornerRadius
  }

  HoverHandler {
    id: hover
    cursorShape: Qt.IBeamCursor
  }

  Keys.priority: Keys.BeforeItem
  Keys.onPressed: function(event) {
    if (event.key === Qt.Key_Escape) {
      area.escapePressed()
      event.accepted = true
    } else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
      area.tabPressed()
      event.accepted = true
    } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
      if (event.modifiers & Qt.ShiftModifier) area.insert(area.cursorPosition, "\n")
      else area.submitted()
      event.accepted = true
    }
  }
}

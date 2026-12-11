pragma ComponentBehavior: Bound

import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Priority picker chip: a colored dot and the name. The dot shows whether
// or not the chip is selected, so the four can be told apart at a glance.
Item {
  id: chip

  property string label: ""
  property color accent: Commons.Color.accent
  property bool selected: false
  property color foreground: Commons.Color.foreground
  property string fontFamily: Style.font.family
  property string tooltipText: ""

  signal clicked()

  implicitWidth: row.implicitWidth + Style.space(16)
  implicitHeight: Style.space(26)

  Rectangle {
    anchors.fill: parent
    radius: height / 2
    color: chip.selected ? Util.alpha(chip.accent, 0.24)
      : hover.hovered ? Util.alpha(chip.accent, 0.10) : "transparent"
    border.width: 1
    border.color: chip.selected ? chip.accent : Util.alpha(chip.accent, hover.hovered ? 0.7 : 0.42)
    Behavior on color { ColorAnimation { duration: Style.duration(90) } }
  }

  Row {
    id: row
    anchors.centerIn: parent
    spacing: Style.space(6)

    Rectangle {
      anchors.verticalCenter: parent.verticalCenter
      width: Style.space(8)
      height: width
      radius: width / 2
      color: chip.accent
    }

    Text {
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: chip.label
      color: chip.selected ? chip.foreground : Qt.darker(chip.foreground, 1.15)
      font.family: chip.fontFamily
      font.pixelSize: Style.font.caption
      font.bold: chip.selected
    }
  }

  HoverHandler {
    id: hover
    cursorShape: Qt.PointingHandCursor
  }

  TapHandler {
    onTapped: chip.clicked()
  }
}

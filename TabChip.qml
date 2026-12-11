pragma ComponentBehavior: Bound

import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// One of the panel's Backlog / Ongoing / Completed tabs: a label, a count
// pill, and an accent underline while selected.
Item {
  id: chip

  property string label: ""
  property int count: 0
  property bool selected: false
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property string fontFamily: Style.font.family

  signal clicked()

  Rectangle {
    anchors.fill: parent
    radius: Math.max(2, Style.cornerRadius - 1)
    color: chip.selected ? Util.alpha(chip.accent, 0.20)
      : hover.hovered ? Util.alpha(chip.foreground, 0.07) : "transparent"
    Behavior on color { ColorAnimation { duration: Style.duration(90) } }

    Rectangle {
      visible: chip.selected
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      anchors.leftMargin: Style.space(8)
      anchors.rightMargin: Style.space(8)
      height: 2
      radius: 1
      color: chip.accent
    }
  }

  Row {
    anchors.centerIn: parent
    spacing: Style.space(6)

    Text {
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: chip.label
      color: chip.selected ? chip.foreground : Qt.darker(chip.foreground, 1.25)
      font.family: chip.fontFamily
      font.pixelSize: Style.font.subtitle
      font.bold: chip.selected
    }

    Rectangle {
      anchors.verticalCenter: parent.verticalCenter
      width: Math.max(Style.space(18), countLabel.implicitWidth + Style.space(8))
      height: Style.space(18)
      radius: height / 2
      color: chip.selected ? Util.alpha(chip.accent, 0.35) : Util.alpha(chip.foreground, 0.10)

      Text {
        id: countLabel
        anchors.centerIn: parent
        textFormat: Text.PlainText
        text: String(chip.count)
        color: chip.foreground
        font.family: chip.fontFamily
        font.pixelSize: Style.font.caption
        font.bold: true
      }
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

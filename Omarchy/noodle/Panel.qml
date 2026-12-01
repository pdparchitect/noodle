import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// The Noodle mark in the bar, and the panel it opens.
Panel {
  id: widget
  moduleName: "noodle"
  ipcTarget: "noodle"

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onOpenedChanged: if (opened) {
    noodle.refresh(true)
    Qt.callLater(function() { if (panel.loadedContent) panel.loadedContent.forceActiveFocus() })
  }

  Service {
    id: noodle
    opened: widget.opened
    refreshSeconds: Math.max(5, Number(widget.setting("refreshIntervalSec", 15)) || 15)
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: widget.bar
    tooltipText: noodle.status
    iconComponent: Component {
      NoodleMark {
        color: noodle.working > 0 ? Commons.Color.accent : widget.barForeground
        opacity: noodle.server === "running" || noodle.server === "unknown" ? 1.0 : 0.5
      }
    }
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.RightButton) noodle.refresh(true)
      else widget.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: widget
    bar: widget.bar
    open: widget.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(380))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(680))

    content: Overview {
      anchors.fill: parent
      service: noodle
      foreground: widget.bar ? widget.bar.foreground : Commons.Color.foreground
      urgent: widget.bar ? widget.bar.urgent : Commons.Color.urgent
      fontFamily: widget.bar ? widget.bar.fontFamily : Style.font.family
      onCloseRequested: widget.close()
      onTabRequested: function(direction) { widget.switchPanel(direction) }
    }
  }
}

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// What the Noodle panel shows: a summary, then a tab each for the bots, the
// computers and the usage. It shows what its service holds and asks the
// service for anything else.
PanelKeyCatcher {
  id: overview

  property var service: null
  property color foreground: Commons.Color.foreground
  property color urgent: Commons.Color.urgent
  property color accent: Commons.Color.accent
  readonly property color dim: Qt.darker(foreground, 1.55)
  property string fontFamily: Style.font.family

  implicitHeight: header.implicitHeight + header.spacing + page.implicitHeight

  onMoveRequested: function(dx, dy) {
    if (dx !== 0) service.stepTab(dx)
    else if (dy !== 0) flick.contentY = Math.max(0, Math.min(flick.contentHeight - flick.height, flick.contentY + dy * Style.space(40)))
  }
  onTextKey: function(key) {
    if (key === "r" || key === "R") service.refresh(true)
    else if (key >= "1" && key <= "3") service.showTab(service.tabs[Number(key) - 1])
  }

  // The summary and the tabs stay put; only the tab's list scrolls.
  Column {
    id: header
    width: parent.width
    spacing: Style.space(12)

    PanelHero {
      width: parent.width
      title: overview.service.t("title")
      meta: overview.service.status
      foreground: overview.foreground
      fontFamily: overview.fontFamily
      iconComponent: Component {
        NoodleMark {
          size: Style.font.display
          color: overview.service.working > 0 ? overview.accent : overview.foreground
        }
      }
      trailingControl: Component {
        PanelActionButton {
          iconText: "󰑐"
          tooltipText: overview.service.t("refresh")
          foreground: overview.foreground
          fontFamily: overview.fontFamily
          onClicked: overview.service.refresh(true)
        }
      }
    }

    ButtonGroup {
      visible: overview.service.server === "running"
      options: overview.service.tabs.map(function(name) { return { value: name, label: overview.service.t("tab." + name) } })
      value: overview.service.tab
      focusable: false
      foreground: overview.foreground
      fontFamily: overview.fontFamily
      fontSize: Style.font.bodySmall
      onChanged: function(value) { overview.service.showTab(value) }
    }
  }

  Flickable {
    id: flick
    anchors.top: header.bottom
    anchors.topMargin: header.spacing
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.bottom: parent.bottom
    contentWidth: width
    contentHeight: page.implicitHeight
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    flickableDirection: Flickable.VerticalFlick
    interactive: contentHeight > height
    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

    Item {
      id: page
      width: flick.width
      implicitHeight: overview.service.server !== "running" ? 0
        : overview.service.tab === "bots" ? botsPage.implicitHeight
        : overview.service.tab === "computers" ? computersPage.implicitHeight
        : usagePage.implicitHeight

      // Bots

      Section {
        id: botsPage
        visible: overview.service.server === "running" && overview.service.tab === "bots"
        empty: overview.service.bots.length === 0 ? overview.service.t("bots.none") : ""

        Repeater {
          model: overview.service.bots
          Row_ {
            required property var modelData
            title: modelData.name
            meta: [modelData.harness, modelData.model, modelData.owner].filter(function(part) { return part !== "" }).join(" · ")
            status: overview.service.botState(modelData.state)
            statusColor: modelData.state === "working" ? overview.accent
              : modelData.state === "failed" ? overview.urgent : overview.dim
          }
        }
      }

      // Computers

      Section {
        id: computersPage
        visible: overview.service.server === "running" && overview.service.tab === "computers"
        empty: overview.service.computers.length === 0 ? overview.service.t("computers.none") : ""

        Repeater {
          model: overview.service.computers
          Row_ {
            required property var modelData
            title: modelData.name
            meta: [modelData.kind, modelData.owner].filter(function(part) { return part !== "" }).join(" · ")
            status: overview.service.computerState(modelData.state)
            statusColor: modelData.state === "Running" ? overview.accent : overview.dim
          }
        }
      }

      // Usage

      Section {
        id: usagePage
        visible: overview.service.server === "running" && overview.service.tab === "usage"
        empty: !overview.service.loginsRead && overview.service.logins.length === 0 ? overview.service.t("logins.checking") : ""

        Row_ {
          visible: overview.service.usage !== null
          title: overview.service.t("usage.week")
          status: overview.service.usage
            ? overview.service.t("usage.tokens", overview.service.tokens(overview.service.usage.tokens ? overview.service.usage.tokens.total : 0))
              + " · $" + Commons.I18n.formatNumber(Number(overview.service.usage.cost) || 0, 2)
            : ""
          statusColor: overview.foreground
        }

        Repeater {
          model: overview.service.logins
          Login { required property var modelData; login: modelData }
        }
      }
    }
  }

  // One tab's rows, or a line saying there are none.
  component Section: Column {
    property string empty: ""
    default property alias rows: rowsColumn.data

    width: parent ? parent.width : 0
    spacing: Style.space(8)

    Text {
      visible: parent.empty !== ""
      width: parent.width
      text: parent.empty
      textFormat: Text.PlainText
      color: overview.dim
      font.family: overview.fontFamily
      font.pixelSize: Style.font.bodySmall
    }

    Column {
      id: rowsColumn
      width: parent.width
      spacing: Style.space(8)
    }
  }

  // A name with a line about it, and its state on the right.
  component Row_: RowLayout {
    property string title: ""
    property string meta: ""
    property string status: ""
    property color statusColor: overview.dim

    width: parent ? parent.width : 0
    spacing: Style.space(8)

    ColumnLayout {
      Layout.fillWidth: true
      spacing: Style.space(1)

      Text {
        Layout.fillWidth: true
        text: title
        textFormat: Text.PlainText
        color: overview.foreground
        font.family: overview.fontFamily
        font.pixelSize: Style.font.body
        elide: Text.ElideRight
      }

      Text {
        visible: meta !== ""
        Layout.fillWidth: true
        text: meta
        textFormat: Text.PlainText
        color: overview.dim
        font.family: overview.fontFamily
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
      }
    }

    Text {
      Layout.alignment: Qt.AlignVCenter
      text: status
      textFormat: Text.PlainText
      color: statusColor
      font.family: overview.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
  }

  // One login: its name, and a meter for each of its usage windows.
  component Login: Column {
    property var login: null

    width: parent ? parent.width : 0
    spacing: Style.space(4)

    Row_ {
      title: login ? login.title : ""
      meta: login ? login.account : ""
      status: login && !login.signedIn ? overview.service.t("login.signedOut") : ""
      statusColor: overview.urgent
    }

    Repeater {
      model: login ? login.windows : []

      Column {
        required property var modelData
        width: parent ? parent.width : 0
        spacing: Style.space(2)

        RowLayout {
          width: parent.width

          Text {
            Layout.fillWidth: true
            text: Model.windowName(modelData.minutes, overview.service.t, overview.service.tn)
              + " · " + overview.service.t("window.used", Commons.I18n.formatNumber(modelData.used))
            textFormat: Text.PlainText
            color: overview.dim
            font.family: overview.fontFamily
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
          }

          Text {
            text: Model.resetIn(modelData.resetsAt, overview.service.now, overview.service.t)
            textFormat: Text.PlainText
            color: overview.dim
            font.family: overview.fontFamily
            font.pixelSize: Style.font.caption
          }
        }

        Rectangle {
          width: parent.width
          height: Style.space(4)
          radius: height / 2
          color: Qt.rgba(overview.foreground.r, overview.foreground.g, overview.foreground.b, 0.15)

          Rectangle {
            width: parent.width * modelData.used / 100
            height: parent.height
            radius: parent.radius
            color: modelData.used >= 90 ? overview.urgent : overview.foreground
          }
        }
      }
    }
  }
}

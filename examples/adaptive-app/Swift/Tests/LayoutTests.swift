#if os(macOS)
  import WebShell
  import XCTest

  /// Invariant 4: another size, inset, keyboard or text size changes the layout and nothing else. Rotation, split view
  /// and Dynamic Type are simulated by the size of the view, the insets and the text size of the page.
  final class LayoutTests: XCTestCase {
    private static let widths = [320.0, 360, 390, 430, 568, 667, 744, 768, 834, 1024, 1194, 1366]
    private static let scales = ["device", "1.25", "1.5", "2"]

    /// Lists what is wider than its box, outside the page, or too small to touch.
    private static let faults = """
      const faults = []
      const root = document.documentElement
      if (root.scrollWidth > innerWidth) faults.push(`the page is ${root.scrollWidth} wide in ${innerWidth}`)
      for (const el of document.querySelectorAll("body *")) {
        const box = el.getBoundingClientRect()
        if (!box.width || !box.height || el.closest("svg")) continue
        const name = el.id || el.className || el.tagName
        if (box.left < -1 || box.right > innerWidth + 1) faults.push(`${name} is outside`)
        if (el.scrollWidth > el.clientWidth + 1 && getComputedStyle(el).display !== "inline") faults.push(`${name} is cut`)
        if (el.matches("a, button, textarea, label") && box.height < 43.5) faults.push(`${name} is ${box.height} high`)
      }
      const app = document.querySelector(".app")
      if (app.scrollHeight > app.clientHeight + 1) faults.push("the app is higher than the window")
      const rest = innerHeight - document.querySelector("main").getBoundingClientRect().bottom
      if (Math.abs(rest) > 1) faults.push(`${rest} px at the bottom are empty`)
      return faults.join("; ")
      """

    @MainActor func testSizesAndInsets() {
      scenario("4. Size, keyboard and text size lose no text, focus or place") { world, invariant in
        let stage = try world.stage()
        try await stage.ready("/notes")
        try await stage.open("/notes/ridge-trail")
        let text = world.random.text(6_000, mark: "ridge-trail layout")
        try await stage.type(text)
        try await stage.untilKept()
        // The person is in the middle of the text and has some of it selected.
        try await stage.js(
          """
          const field = document.getElementById("text")
          window.sameField = field
          field.setSelectionRange(1200, 1260)
          field.scrollTop = field.scrollHeight * 0.4
          await new Promise(done => setTimeout(done, 100))
          return 0
          """)
        var layouts: Set<String> = []
        for width in Self.widths {
          for scale in Self.scales {
            let isPhone = width < 700
            let height = isPhone && width > 500 ? 390.0 : isPhone ? 844 : 1024
            let bars = BridgeInsets(
              top: isPhone && height < 500 ? 32 : 91, right: height < 500 ? 59 : 0,
              bottom: isPhone ? (height < 500 ? 70 : 83) : 20, left: height < 500 ? 59 : 0)
            stage.resize(width, height, bars: bars)
            stage.showKeyboard(height: world.random.below(2) == 0 ? 0 : height < 500 ? 200 : 336)
            try await stage.js("appearance.write({ scale }); return 0", ["scale": scale])
            let place = "\(Int(width)) px, text \(scale)"
            try await stage.until("the size \(place)") {
              await stage.peek("innerWidth === \(Int(width - bars.left - bars.right))") == "true"
            }
            let state = try await stage.js(
              """
              await new Promise(done => setTimeout(done, 60))
              const field = document.getElementById("text")
              const list = getComputedStyle(document.querySelector(".list")).display !== "none"
              return [
                field === window.sameField, document.activeElement === field,
                field.selectionStart === 1200 && field.selectionEnd === 1260,
                Math.abs(field.scrollTop / field.scrollHeight - 0.4) < 0.03, list ? "two" : "one",
              ].join()
              """).split(separator: ",")
            invariant.check(state[0] == "true", "\(place): the field is another one")
            invariant.check(state[1] == "true", "\(place): the focus is gone")
            invariant.check(state[2] == "true", "\(place): the selection is gone")
            invariant.check(state[3] == "true", "\(place): the text moved")
            layouts.insert("\(state[4]) \(Int(width))")
            invariant.same(try await stage.typed, text, place)
          }
        }
        invariant.check(layouts.contains("one 390") && layouts.contains("two 1194"), "the layout did not change")
        invariant.check(!layouts.contains("two 667"), "two columns do not fit in 667 px")
        stage.close()
      }
    }

    /// A long note that nobody changed: from the server, and from a draft.
    @MainActor func testPlaceInALoadedNote() {
      scenario("4. A rotation keeps the place in a note that was only opened") { world, invariant in
        let stage = try world.stage()
        try await stage.ready("/notes")
        let text = world.random.text(9_000, mark: "a long note")
        world.server.change("ridge-trail", to: text)
        try await stage.open("/notes/ridge-trail")
        for source in ["the server", "a draft"] {
          if source == "a draft" {
            try await stage.type(text + "more")
            try await stage.untilKept()
            try await stage.restartPage("/notes/ridge-trail")
          }
          try await stage.js("const field = document.getElementById('text'); field.scrollTop = field.scrollHeight / 2; return 0")
          for (width, height) in [(844.0, 390.0), (390, 844), (1024, 768)] {
            try await Task.sleep(nanoseconds: 50_000_000)
            stage.resize(width, height)
            try await stage.until("the size") { await stage.peek("innerWidth") == "\(Int(width))" }
            try await Task.sleep(nanoseconds: 100_000_000)
            let place = Double(await stage.peek("text.scrollTop / text.scrollHeight")) ?? -1
            invariant.check(abs(place - 0.5) < 0.03, "\(source) at \(Int(width)) px: the place is \(place)")
          }
        }
        stage.close()
      }
    }

    /// The first look at the size comes after the first frame. A person, or a slow device, can be faster than that.
    /// Nothing waits between the start and the scroll here, so the order is always the same.
    @MainActor func testAScrollBeforeTheFirstLookAtTheSize() {
      scenario("4. A scroll before the first look at the size stays") { world, invariant in
        let stage = try world.stage()
        try await stage.ready("/notes")
        let text = world.random.text(9_000, mark: "a long note")
        for start in ["with its text", "without text"] {
          let places = try await stage.js(
            """
            const { keepPlace } = await import("/app/place.js")
            const rest = () => new Promise(done => setTimeout(done, 300))
            const area = document.createElement("textarea")
            area.style.cssText = "position: fixed; top: 0; left: 0; width: 300px; height: 200px; font-size: 16px"
            if (start === "with its text") area.value = text
            document.body.append(area)
            keepPlace(area)
            area.value = text  // The bar at the side can come now, and it takes room from the lines.
            area.scrollTop = area.scrollHeight / 2
            const places = []
            for (const width of [300, 500, 300]) {
              area.style.width = `${width}px`
              await rest()
              places.push(area.scrollTop / area.scrollHeight)
            }
            area.remove()
            return places.join(" ")
            """, ["text": text, "start": start]
          ).split(separator: " ").compactMap { Double($0) }
          invariant.check(places.count == 3, "\(start): there is no place")
          for (place, width) in zip(places, [300, 500, 300]) {
            invariant.check(abs(place - 0.5) < 0.03, "\(start) at \(width) px: the place is \(place)")
          }
        }
        // The same in the note itself, with its own start, its own style and a text from the server.
        world.server.change("ridge-trail", to: text)
        for round in 1...3 {
          try await stage.follow("/notes/ridge-trail")
          try await stage.until("the text") {
            (try? await stage.js(
              """
              const field = document.getElementById("text")
              if (location.pathname !== "/notes/ridge-trail" || !field || field.readOnly || !field.value) return "no"
              field.scrollTop = field.scrollHeight / 2
              return "yes"
              """, seconds: 2)) == "yes"
          }
          try await stage.ready("/notes/ridge-trail")
          try await Task.sleep(nanoseconds: 300_000_000)
          let place = Double(await stage.peek("text.scrollTop / text.scrollHeight")) ?? -1
          invariant.check(abs(place - 0.5) < 0.03, "round \(round): the place is \(place)")
          try await stage.open("/notes")
        }
        stage.close()
      }
    }

    /// The keyboard is open, and the lines break again while the person scrolls or types. The person goes first.
    @MainActor func testAPersonWhoScrollsOrTypesGoesFirst() {
      scenario("4. Nothing moves the text of a person who scrolls or types") { world, invariant in
        let stage = try world.stage()
        try await stage.ready("/notes")
        try await stage.open("/notes/ridge-trail")
        let text = world.random.text(9_000, mark: "a long note")
        try await stage.type(text)
        try await stage.untilKept()
        let padding = "getComputedStyle(document.querySelector('.app')).padding"
        for act in ["wheel", "touchmove", "keydown", "input"] {
          try await stage.js(
            """
            const field = document.getElementById("text")
            field.scrollTop = field.scrollHeight / 2
            await new Promise(done => setTimeout(done, 300))  // Now it is a place to keep.
            return 0
            """)
          let before = Double(await stage.peek("text.scrollTop")) ?? -1
          stage.showKeyboard(height: 336)
          try await stage.until("the keyboard") { await stage.peek(padding) == "0px 0px 253px" }
          try await Task.sleep(nanoseconds: 100_000_000)
          let withKeyboard = Double(await stage.peek("text.scrollTop")) ?? -2
          invariant.check(abs(withKeyboard - before) <= 1, "\(act): the keyboard moved the text from \(before) to \(withKeyboard)")
          // All in one step of the page, so no frame comes between the person and the new line breaks.
          let after = try await stage.js(
            """
            const field = document.getElementById("text")
            if (act === "input") field.focus({ preventScroll: true })
            field.scrollTop = 120
            field.dispatchEvent(new Event(act, { bubbles: true }))
            field.style.width = "80%"
            await new Promise(done => setTimeout(done, 100))
            const top = field.scrollTop
            field.style.width = ""
            await new Promise(done => setTimeout(done, 400))
            return top
            """, ["act": act])
          invariant.check(abs((Double(after) ?? -1) - 120) <= 1, "\(act): the text went from 120 to \(after)")
          stage.showKeyboard(height: 0)
          try await stage.until("no keyboard") { await stage.peek(padding) == "0px" }
          invariant.same(try await stage.typed, text, act)
        }
        try await stage.untilKept()
        invariant.same(stage.draftText("ridge-trail") ?? "none", text, "the draft")
        stage.close()
      }
    }

    /// At its end a text cannot scroll further, so WebKit moves it when the lines get longer. That must not add up.
    @MainActor func testTheEndOfALongNote() {
      scenario("4. The end of a long note is still there after ten rotations") { world, invariant in
        let stage = try world.stage()
        try await stage.ready("/notes")
        world.server.change("ridge-trail", to: world.random.text(9_000, mark: "a long note"))
        try await stage.open("/notes/ridge-trail")
        try await stage.js(
          """
          const field = document.getElementById("text")
          field.scrollTop = field.scrollHeight
          await new Promise(done => setTimeout(done, 300))
          return 0
          """)
        let rest = "text.scrollHeight - text.clientHeight - text.scrollTop"
        for turn in 1...10 {
          for (width, height) in [(844.0, 390.0), (390, 844)] {
            stage.resize(width, height)
            try await stage.until("the size") { await stage.peek("innerWidth") == "\(Int(width))" }
            try await Task.sleep(nanoseconds: 100_000_000)
          }
          let distance = Double(await stage.peek(rest)) ?? -1
          invariant.check(abs(distance) <= 2, "turn \(turn): the end is \(distance) px away")
        }
        stage.close()
      }
    }

    /// Text in Arabic or Hebrew runs from the right, and a page in such a language points Back to the right.
    @MainActor func testRightToLeft() {
      scenario("4. Text from right to left stands on its side, and Back points the right way") { world, invariant in
        let stage = try world.stage()
        try await stage.ready("/notes")
        try await stage.open("/notes/bread")
        let direction = "getComputedStyle(document.getElementById('text')).direction"
        let arrow = "getComputedStyle(document.querySelector('.back svg')).transform"
        invariant.same(await stage.peek(direction), "ltr", "an English text")
        invariant.same(await stage.peek(arrow), "none", "Back in English")
        try await stage.type("خبز الجاودار")
        invariant.same(await stage.peek(direction), "rtl", "an Arabic text")
        try await stage.js("document.documentElement.dir = 'rtl'; return 0")
        invariant.same(await stage.peek(arrow), "matrix(-1, 0, 0, 1, 0, 0)", "Back in a page from right to left")
        for width in [320.0, 390, 1366] {
          stage.resize(width, 844)
          try await stage.until("the size") { await stage.peek("innerWidth === \(Int(width))") == "true" }
          let faults = try await stage.js("await new Promise(requestAnimationFrame); " + Self.faults)
          invariant.check(faults.isEmpty, "from right to left at \(Int(width)) px: \(faults)")
        }
        stage.close()
      }
    }

    @MainActor func testOverflow() {
      scenario("4. Nothing is cut or outside at 320 to 1,366 px and 100 to 200% text") { world, invariant in
        let stage = try world.stage()
        try await stage.ready("/notes")
        invariant.check(await stage.peek("document.visibilityState") == "visible", "the page is not drawn")
        for path in ["/notes", "/notes/bread", "/settings"] {
          if path == "/settings" { stage.selectTab("settings"); try await stage.ready(path) } else {
            try await stage.open(path)
          }
          if path == "/notes/bread" {  // The longest messages this page has.
            try await stage.type("a text that is not saved")
            world.server.fail(with: .breakBeforeSave)
            try await stage.tapSave()
            try await stage.until("a message") { await !stage.problem.isEmpty }
          }
          for width in Self.widths {
            for scale in Self.scales {
              for hasBars in [true, false] {
                stage.resize(
                  width, 844, bars: hasBars ? BridgeInsets(top: 91, right: 0, bottom: 83, left: 0)
                    : BridgeInsets(top: 0, right: 0, bottom: 0, left: 0))
                try await stage.js("appearance.write({ scale }); return 0", ["scale": scale])
                try await stage.until("the size") { await stage.peek("innerWidth === \(Int(width))") == "true" }
                let faults = try await stage.js("await new Promise(requestAnimationFrame); " + Self.faults)
                invariant.check(faults.isEmpty, "\(path) at \(Int(width)) px, text \(scale): \(faults)")
              }
            }
          }
        }
        stage.close()
      }
    }

    /// The shell says what covers the web view: nothing between the bars, then the keyboard, then the bars of a shell
    /// that lets the page reach under them.
    @MainActor func testSafeAreaAndKeyboard() {
      scenario("4. The page keeps clear of the bars and the keyboard, once") { world, invariant in
        let stage = try world.stage()
        try await stage.ready("/notes")
        try await stage.open("/notes/bread")
        let padding = "getComputedStyle(document.querySelector('.app')).padding"
        invariant.same(await stage.peek(padding), "0px", "inside the safe area")
        stage.showKeyboard(height: 336)
        try await stage.until("the keyboard") { await stage.peek(padding) == "0px 0px 253px" }
        let save = await stage.peek("document.getElementById('save').getBoundingClientRect().bottom <= innerHeight - 253")
        invariant.check(save == "true", "the keyboard covers Save")
        stage.showKeyboard(height: 0)
        try await stage.until("no keyboard") { await stage.peek(padding) == "0px" }
        try await stage.js(
          """
          const { epoch } = window.__webShellBridge
          const detail = { type: "viewport", version: 2, epoch, seq: 1000, width: innerWidth, height: innerHeight,
            top: 47, right: 21, bottom: 34, left: 59, keyboard: 0 }
          dispatchEvent(new CustomEvent("webshell:message", { detail }))
          return 0
          """)
        invariant.same(await stage.peek(padding), "47px 21px 34px 59px", "under the bars")
        // The keyboard covers the bar at the bottom, so only the higher of the two counts.
        try await stage.js(
          """
          const { epoch } = window.__webShellBridge
          const detail = { type: "viewport", version: 2, epoch, seq: 1001, width: innerWidth, height: innerHeight,
            top: 47, right: 21, bottom: 34, left: 59, keyboard: 253 }
          dispatchEvent(new CustomEvent("webshell:message", { detail }))
          return 0
          """)
        invariant.same(await stage.peek(padding), "47px 21px 253px 59px", "the keyboard over the bar")
        stage.close()
      }
    }

    /// The person writes with an input method, and the device turns before the word is confirmed.
    @MainActor func testNativeInput() {
      scenario("4. A word that is not confirmed yet survives a rotation") { world, invariant in
        let stage = try world.stage()
        try await stage.ready("/notes")
        try await stage.open("/notes/bread")
        try await stage.type("")
        stage.insert("Rye ")
        stage.compose("cao")
        try await stage.until("the marked text") { try await stage.typed == "Rye cao" }
        stage.resize(844, 390, bars: BridgeInsets(top: 32, right: 59, bottom: 70, left: 59))
        try await stage.until("the rotation") { await stage.peek("innerWidth") == "726" }
        invariant.same(try await stage.typed, "Rye cao", "marked text")
        stage.insert("草")
        try await stage.until("the word") { try await stage.typed == "Rye 草" }
        try await stage.untilKept()
        invariant.same(stage.draftText("bread") ?? "none", "Rye 草", "the draft")
        stage.close()
      }
    }

    @MainActor func testSettingsReachTheOtherTab() {
      scenario("   A new text size in Settings reaches the open note") { world, invariant in
        let stage = try world.stage()
        try await stage.ready("/notes")
        try await stage.open("/notes/bread")
        stage.selectTab("settings")
        try await stage.ready("/settings")
        try await stage.js("document.querySelector('[name=scale][value=\"2\"]').click(); return 0")
        stage.selectTab("notes")
        try await stage.until("the size") {
          await stage.peek("getComputedStyle(document.getElementById('text')).fontSize") == "32px"
        }
        invariant.check(true, "")
        stage.close()
      }
    }

    /// Only for the pictures of the README and the report: `ADAPTIVE_APP_PICTURES=<folder>`.
    @MainActor func testPictures() {
      guard let folder = Plan.pictures else { return }
      scenario("   Pictures") { world, invariant in
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stage = try world.stage()
        try await stage.ready("/notes")
        @MainActor func shoot(_ name: String) async throws {
          for (width, height, bars) in [
            (390.0, 844.0, BridgeInsets(top: 91, right: 0, bottom: 83, left: 0)),
            (1440, 900, BridgeInsets(top: 74, right: 0, bottom: 0, left: 0)),
          ] {
            stage.resize(width, height, bars: bars)
            for dark in [false, true] {
              let file = folder.appendingPathComponent("app-\(name)-\(Int(width))-\(dark ? "dark" : "light").png")
              try await stage.snapshot(dark: dark).write(to: file)
              invariant.check(true, "")
            }
          }
        }
        try await stage.open("/notes/seed-order")
        try await stage.type(world.server.note("seed-order").text + "\nTwo trays for the window.")
        try await stage.untilKept()
        try await stage.open("/notes")
        try await stage.until("the badge") { await stage.peek("document.querySelectorAll('.badge:not([hidden])').length") == "1" }
        try await shoot("list")
        try await stage.open("/notes/ridge-trail")
        try await stage.type(world.server.note("ridge-trail").text + "\n\nPack the small tent. 草稿 🌧️")
        try await stage.untilKept()
        try await shoot("kept")
        stage.showKeyboard(height: 336)
        try await shoot("keyboard")
        stage.showKeyboard(height: 0)
        await world.server.stop()
        try await stage.tapSave()
        try await stage.until("offline") { await !stage.problem.isEmpty }
        try await shoot("offline")
        try await world.server.start()
        world.server.fail(with: .holdAnswer)
        try await stage.tapSave()
        try await stage.until("sending") { await stage.kept == "Saving the note…" }
        try await shoot("saving")
        try await stage.tapCancel()
        try await stage.until("unknown") { await !stage.problem.isEmpty }
        try await stage.js("appearance.write({ scale: '2' }); return 0")
        try await shoot("unknown-large-text")
        try await stage.js("appearance.write({ scale: 'device' }); return 0")
        try await stage.open("/notes")
        try await stage.open("/notes/bread")
        try await stage.type("Less water: 320 g.")
        world.server.change("bread", to: "Less water: 330 g.")
        try await stage.tapSave()
        try await stage.until("changed") { await !stage.problem.isEmpty }
        try await shoot("changed")
        try await stage.untilKept()
        try await stage.writeDraft("bread", "Less water: 300 g.")
        try await stage.type("Less water: 310 g.")
        try await stage.until("the question") { await stage.kept == "Not saved yet" }
        try await shoot("two-drafts")
        try await stage.tap("other")
        try await stage.untilKept()
        try await stage.type("خبز الجاودار: ماء أقل، ٣٢٠ غرام")
        try await stage.js("document.documentElement.dir = 'rtl'; return 0")
        try await shoot("right-to-left")
        stage.selectTab("settings")
        try await stage.ready("/settings")
        try await shoot("settings")
        stage.close()
      }
    }
  }
#endif

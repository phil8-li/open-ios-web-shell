// The place in a long text, without a browser. `LayoutTests.swift` looks at the same rules in WebKit.
import assert from "node:assert/strict"
import { test } from "node:test"
import { keepPlace } from "../web/place.js"
import { Area } from "./area.mjs"

const near = (area, part, message) => assert.ok(Math.abs(area.place - part) < 0.03, `${message}: the place is ${area.place}`)
function open(options) {
  const area = new Area(options)
  keepPlace(area, area.options)
  return area
}
const half = (area) => { area.scrollTop = area.scrollHeight / 2 }

test("A scroll before the first look at the size stays", () => {
  const area = open()
  half(area)
  area.rest()
  near(area, 0.5, "after the first frame")
})

test("A scroll stays when the text of the note brought a scroll bar in the same moment", () => {
  const area = open({ length: 10, bar: 15 })
  area.rest()
  area.length = 9_000
  half(area)
  area.rest()
  near(area, 0.5, "with the bar")
})

test("Fifty rotations keep the place, also near the end", () => {
  for (const part of [0.02, 0.5, 0.8, 0.95]) {
    const area = open()
    area.rest()
    area.scrollTop = area.scrollHeight * part
    area.rest()
    const first = area.scrollTop
    for (let turn = 0; turn < 50; turn++) {
      Object.assign(area, { width: 844, height: 180 })
      area.rest()
      near(area, Math.min(part, 1 - area.height / area.scrollHeight), `turn ${turn}, wide`)
      Object.assign(area, { width: 390, height: 400 })
      area.rest()
      assert.ok(Math.abs(area.scrollTop - first) <= 1, `turn ${turn}: ${area.scrollTop} in place of ${first}`)
    }
  }
})

test("Another text size keeps the place", () => {
  const area = open()
  half(area)
  area.rest()
  for (const font of [20, 32, 16]) {
    Object.assign(area, { font, height: area.height + 1 })
    area.rest()
    near(area, 0.5, `${font} px`)
  }
})

test("One pixel that WebKit adds with another text size is not the person", () => {
  const area = open()
  half(area)
  area.rest()
  area.font = 20
  area.scrollTop += 1
  area.rest()
  near(area, 0.5, "20 px")
})

test("The keyboard moves nothing", () => {
  const area = open()
  half(area)
  area.rest()
  const before = area.scrollTop
  area.height = 150
  area.scrollTop = before + 90 // WebKit shows the line with the cursor.
  area.rest()
  assert.equal(area.scrollTop, before + 90)
  area.height = 400
  area.rest()
  assert.equal(area.scrollTop, before + 90)
})

test("A keyboard that brings a scroll bar moves nothing either", () => {
  const area = open({ length: 1_000, bar: 15 })
  half(area)
  area.rest()
  const first = area.scrollTop
  Object.assign(area, { width: 1_024, height: 640 }) // The whole text fits now.
  area.rest()
  assert.equal(area.scrollTop, 0)
  area.height = 100
  area.rest()
  assert.equal(area.scrollTop, 0)
  Object.assign(area, { width: 390, height: 400 })
  area.rest()
  assert.equal(area.scrollTop, first)
})

for (const name of ["wheel", "touchmove", "keydown", "input"]) {
  test(`A person who scrolls or types goes first: ${name}`, () => {
    const area = open()
    half(area)
    area.rest()
    area.act(name)
    area.width = 500 // A little wider: the text gets shorter, and a restored place would be higher up.
    area.scrollTop = 40
    area.rest()
    assert.equal(area.scrollTop, 40)
    area.width = 390 // Nobody touches it now. The new place is the one to keep.
    const part = 40 / area.scrollHeight
    area.rest()
    assert.ok(area.scrollTop < 60, `back at ${area.place}, not at ${part}`)
  })
}

test("The text still rolls after the finger is gone", () => {
  const area = open()
  half(area)
  area.rest()
  area.act("touchend")
  for (let frame = 0; frame < 60; frame++) {
    area.scrollTop -= 10
    area.frame()
  }
  const before = area.scrollTop
  area.width = 500
  area.scrollTop = before - 10
  area.frame()
  area.frame()
  assert.equal(area.scrollTop, before - 10)
})

test("A field that is not on screen keeps its place", () => {
  const area = open()
  half(area)
  area.rest()
  area.height = 0
  area.rest()
  Object.assign(area, { width: 844, height: 180 })
  area.rest()
  near(area, 0.5, "on screen again")
})

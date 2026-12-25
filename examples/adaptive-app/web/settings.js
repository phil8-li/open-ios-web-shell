import "./shell.js" // The app then knows this page, and tells it about the safe area and the tab bar.

const form = document.getElementById("appearance")
for (const [name, value] of Object.entries(appearance.read())) form.elements[name].value = value
form.onchange = ({ target }) => appearance.write({ [target.name]: target.value })

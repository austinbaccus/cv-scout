// One column with standard headings, so hiring software reads the text in the right order.
// All text arrives as data and is shown as it is: nothing an agent writes can run as Typst code.
#let r = json(bytes(sys.inputs.resume))

#set document(title: r.contact.Name + " Resume", author: r.contact.Name)
#let mode = sys.inputs.at("mode", default: "plain")
#set page(width: 8.5in, height: if mode == "measure" { auto } else { 11in }, margin: (x: 0.65in, y: 0.55in))
#set text(font: "Libertinus Serif", size: 10.5pt, lang: "en", hyphenate: false)
#set par(leading: 0.55em, spacing: 0.6em)
#set list(indent: 0.4em, body-indent: 0.5em, spacing: 0.55em, marker: [•])
#show heading.where(level: 1): set text(size: 20pt)
#show heading.where(level: 2): it => block(above: 1em, below: 0.6em, width: 100%, stroke: (bottom: 0.5pt), inset: (bottom: 3pt), text(size: 11.5pt, it.body))

// Shares what is left of an almost full page between the sections.
#let gap = if mode == "spread" { v(1fr) }

#let short(url) = url.replace(regex("^https?://(www\.)?"), "").trim("/", at: end)

#let entry(e) = block(above: 0.85em, below: 0.5em, breakable: false, {
  strong(e.name)
  if e.title != "" [, #e.title]
  if e.link != "" [ (#link(e.link, short(e.link)))]
  if e.dates != "" { box(width: 1fr, repeat(justify: false)[~]); e.dates }
})

#align(center, text(size: 9.5pt)[
  #heading(level: 1, r.contact.Name)
  #let line(..parts) = parts.pos().join("  |  ")
  #line(r.contact.Location, r.contact.Phone, link("mailto:" + r.contact.Email, r.contact.Email)) \
  #line(..("GitHub", "LinkedIn").filter(k => k in r.contact).map(k => link(r.contact.at(k), short(r.contact.at(k)))))
])

#if r.summary != "" [
  == Summary
  #r.summary
]

#gap
== Experience
#for e in r.experience {
  entry(e)
  list(..e.bullets)
}

#if r.projects.len() > 0 [
  #gap
  == Projects
  #for e in r.projects {
    entry(e)
    list(..e.bullets)
  }
]

#gap
== Skills
#for s in r.skills [
  *#s.group:* #s.items \
]

#if r.education.len() > 0 [
  #gap
  == Education
  #for e in r.education {
    entry(e)
    if e.gpa != "" [GPA #e.gpa]
  }
]

#context [#metadata(here().position().y / 1in) <end>]

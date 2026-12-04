#!/usr/bin/env ruby
# Offline smoke test for sync_notion.rb's block-conversion and rendering
# logic, using synthetic Notion API shapes instead of a real workspace.
# Run with: ruby scripts/test_sync_notion.rb

require_relative 'sync_notion'

failures = []

def check(desc, failures)
  yield ? (print '.') : (failures << desc)
rescue StandardError => e
  failures << "#{desc} raised #{e.class}: #{e.message}"
end

def rt(text, opts = {})
  { 'plain_text' => text, 'href' => opts[:href], 'annotations' => { 'bold' => !!opts[:bold], 'italic' => !!opts[:italic] } }
end

# ---- rich_text_to_html ------------------------------------------------------

check('plain text passes through escaped', failures) do
  rich_text_to_html([rt('A & B')]) == 'A &amp; B'
end

check('italic wraps in <em>', failures) do
  rich_text_to_html([rt('word', italic: true)]) == '<em>word</em>'
end

check('link wraps in <a href>', failures) do
  rich_text_to_html([rt('click', href: 'https://x.com')]) == '<a href="https://x.com">click</a>'
end

# ---- slugify ----------------------------------------------------------------

check('slugify lowercases and hyphenates', failures) do
  slugify('A Self-Serve Color System!') == 'a-self-serve-color-system'
end

# ---- build_full_title --------------------------------------------------------

check('full title uses the explicit Title field when set', failures) do
  build_full_title('Character Illustration System', 'Character Illustration System for Tempo Software') ==
    'Character Illustration System for Tempo Software'
end

check('full title falls back to the plain name when Title is blank', failures) do
  build_full_title('Industrial Site Navigation', '') == 'Industrial Site Navigation' &&
    build_full_title('Industrial Site Navigation', nil) == 'Industrial Site Navigation'
end

# ---- build_case_structure ----------------------------------------------------

def block(type, data)
  { 'id' => "id-#{rand(1_000_000)}", 'type' => type, type => data }
end

# stub network image download so the test runs fully offline
def download_image(_url, stable_key)
  "/assets/images/notion-#{stable_key}.webp"
end

blocks = [
  block('paragraph', { 'rich_text' => [rt('Intro paragraph one.')] }),
  block('paragraph', { 'rich_text' => [rt('Intro paragraph two.')] }),
  block('heading_3', { 'rich_text' => [rt('Task')] }),
  block('paragraph', { 'rich_text' => [rt('Task body.')] }),
  block('image', { 'type' => 'external', 'external' => { 'url' => 'https://example.com/a.png' }, 'caption' => [rt('A caption')] }),
  block('heading_3', { 'rich_text' => [rt('Process')] }),
  block('paragraph', { 'rich_text' => [rt('Process body one.')] }),
  block('paragraph', { 'rich_text' => [rt('Process body two.')] }),
  block('image', { 'type' => 'external', 'external' => { 'url' => 'https://example.com/b.png' }, 'caption' => [] }),
  block('paragraph', { 'rich_text' => [rt('Untitled trailing section.')] })
]

structure = build_case_structure(blocks, 'test-slug')

check('intro has exactly the 2 leading paragraphs', failures) do
  structure[:intro] == ['Intro paragraph one.', 'Intro paragraph two.']
end

check('produces 5 body blocks in order: section, figure, section, figure, section', failures) do
  structure[:blocks].map { |b| b[:type] } == %i[section figure section figure section]
end

check('Task section has the right label and paragraph', failures) do
  s = structure[:blocks][0]
  s[:label] == 'Task' && s[:paragraphs] == ['Task body.']
end

check('first figure carries its caption', failures) do
  structure[:blocks][1][:caption] == 'A caption'
end

check('second figure with empty caption array yields empty string caption', failures) do
  structure[:blocks][3][:caption] == ''
end

check('Process section groups both paragraphs under one label', failures) do
  s = structure[:blocks][2]
  s[:label] == 'Process' && s[:paragraphs] == ['Process body one.', 'Process body two.']
end

check('trailing paragraph with no heading becomes an unlabeled section', failures) do
  s = structure[:blocks][4]
  s[:label].nil? && s[:paragraphs] == ['Untitled trailing section.']
end

# ---- template rendering (smoke test: no exceptions, key strings present) ---

check('the old home page template is gone (index.html is generated from home.html.erb)', failures) do
  !File.exist?(File.join(ROOT, 'templates', 'index.html.erb')) &&
    File.exist?(File.join(ROOT, 'templates', 'home.html.erb'))
end

check('project.html.erb renders full structure and more-projects list', failures) do
  html = render('project.html.erb', {
                   title: 'Project A',
                   description: 'A short description.',
                   intro_paragraphs: ['Intro text.'],
                   blocks: structure[:blocks],
                   other_projects: [{ slug: 'proj-b', title: 'Project B' }]
                 })
  html.include?('Project A') &&
    html.include?('A short description.') &&
    html.include?('Intro text.') &&
    html.include?('class="section-label">Task<') &&
    html.include?('class="case-caption">A caption<') &&
    html.include?('/proj-b.html') &&
    html.include?('Project B') &&
    html.include?('Back home') &&
    html.include?('Back to top')
end

check('project.html.erb omits the description meta tag when blank', failures) do
  html = render('project.html.erb', {
                   title: 'Project A', description: '', intro_paragraphs: [], blocks: [], other_projects: []
                 })
  !html.include?('name="description"')
end

# ---- /about page -------------------------------------------------------------

def about_row(name, link, color = nil, white: nil)
  props = {
    'Name' => { 'type' => 'title', 'title' => [{ 'plain_text' => name }] },
    'Link' => { 'type' => 'rich_text', 'rich_text' => link ? [{ 'plain_text' => link }] : [] }
  }
  props['Color'] = { 'type' => 'rich_text', 'rich_text' => [{ 'plain_text' => color }] } if color
  props['White'] = { 'type' => 'checkbox', 'checkbox' => white } unless white.nil?
  { 'properties' => props }
end

# ---- card colors ------------------------------------------------------------

require 'stringio'

# Runs the block with $stdout/$stderr captured; returns [stdout, stderr].
def capture_streams
  old_out = $stdout
  old_err = $stderr
  $stdout = StringIO.new
  $stderr = StringIO.new
  yield
  [$stdout.string, $stderr.string]
ensure
  $stdout = old_out
  $stderr = old_err
end

check('parse_pill_colors normalizes one HEX (with/without #, 3 or 6 digits, any case)', failures) do
  parse_pill_colors('#FF6600') == ['#ff6600'] &&
    parse_pill_colors('ff6600') == ['#ff6600'] &&
    parse_pill_colors('#f60') == ['#ff6600']
end

check('parse_pill_colors splits ";" lists, tolerating spaces and a trailing ";"', failures) do
  parse_pill_colors('#FF0000; #0000ff;') == ['#ff0000', '#0000ff']
end

check('parse_pill_colors rejects blank cells and any invalid entry (whole cell ignored)', failures) do
  parse_pill_colors('').nil? && parse_pill_colors(nil).nil? &&
    parse_pill_colors('red').nil? && parse_pill_colors('#12').nil? &&
    parse_pill_colors('#ff0000;banana').nil? && parse_pill_colors('#ff0000; url(x)').nil?
end

check('pill_style: a single color is a plain fill, several make a left-to-right gradient', failures) do
  pill_style(['#ffd400'], false).start_with?('--pill-bg: #ffd400;') &&
    pill_style(['#ff0000', '#0000ff'], false).start_with?('--pill-bg: linear-gradient(to right, #ff0000, #0000ff);')
end

check('pill_style: label color is only what the White checkbox says, never guessed from the fill', failures) do
  # black label on a near-black fill and white label on a pale one: the
  # editor's call wins, even when it is a poor choice
  pill_style(['#111111'], false).include?('--pill-fg: #000000') &&
    pill_style(['#ffd400'], true).include?('--pill-fg: #ffffff') &&
    pill_style(['#111111'], true).include?('--pill-fg: #ffffff') &&
    pill_style(['#ffd400'], false).include?('--pill-fg: #000000')
end

check('pill_style: without a fill, only a ticked White changes anything', failures) do
  pill_style(nil, false).nil? && pill_style(nil, true) == '--pill-fg: #ffffff'
end

check('pill_style: nothing about hover is emitted (hover only adds the outline, in CSS)', failures) do
  [pill_style(['#ffd400'], false), pill_style(['#0a2a8a'], true),
   pill_style(['#ff0000', '#0000ff'], true), pill_style(nil, true)].none? { |s| s.include?('hover') } &&
    pill_style(['#ffd400'], false) == '--pill-bg: #ffd400; --pill-fg: #000000'
end

check('the stylesheet never changes the label color on hover for the about buttons', failures) do
  css = File.read(File.join(ROOT, 'assets/css/style.css'))
  hover_rule = css[/\.about-link:hover,\s*\.about-link:focus-visible\s*\{[^}]*\}/]
  # `outline-color` is fine; a bare `color:` declaration is what must not be there
  !hover_rule.nil? &&
    hover_rule.include?('outline-color: var(--accent)') &&
    hover_rule.scan(/(?<![-\w])color:/).empty?
end

check('about_cards_from_rows: Color paints, White ticks the label white, both are independent', failures) do
  rows = [
    about_row('Plain', 'https://a.example/'),
    about_row('Plain white', 'https://a2.example/', white: true),
    about_row('Plain unticked', 'https://a3.example/', white: false),
    about_row('Solid', 'https://b.example/', '#ff6600'),
    about_row('Solid white', 'https://b2.example/', '#001a66', white: true),
    about_row('Gradient', 'https://c.example/', '#ff0000;#0000ff'),
    about_row('Broken', 'https://d.example/', 'orange'),
    about_row('Broken white', 'https://d2.example/', 'orange', white: true)
  ]
  result = nil
  capture_streams { result = about_cards_from_rows(rows) }
  styles = result.map { |c| c[:style] }
  styles[0].nil? &&
    styles[1] == '--pill-fg: #ffffff' &&
    styles[2].nil? &&
    styles[3].include?('--pill-bg: #ff6600') && styles[3].include?('--pill-fg: #000000') &&
    styles[4].include?('--pill-bg: #001a66') && styles[4].include?('--pill-fg: #ffffff') &&
    styles[5].include?('linear-gradient') &&
    styles[6].nil? &&
    styles[7] == '--pill-fg: #ffffff'
end

check('an invalid Color is reported on stderr instead of failing', failures) do
  _out, err = capture_streams { about_cards_from_rows([about_row('Broken', 'https://d.example/', 'orange')]) }
  err.include?('ignoring invalid Color') && err.include?('Broken')
end

check('every button carries its load-order index, plus its colors only when given', failures) do
  html = render('home.html.erb', {
                   heading: 'T', bio_paragraphs: ['d'],
                   cards: [{ label: 'Plain', url: 'https://a.example/', mailto: false, style: nil },
                           { label: 'Tinted', url: 'https://b.example/', mailto: false, style: pill_style(['#ffd400'], false) }]
                 })
  html.include?('style="--i: 0"') &&
    html.include?('style="--i: 1; --pill-bg: #ffd400; --pill-fg: #000000"') &&
    html.include?('<header class="hero about-hero">')
end

cards = about_cards_from_rows([
                                about_row('Portfolio', 'https://pozdnovato.com/'),
                                about_row('Email', 'mailto:me@example.com'),
                                about_row('Draft with no link', nil),
                                about_row('', 'https://example.com/no-label')
                              ])

check('about cards keep complete rows in order and skip half-filled drafts', failures) do
  cards.map { |c| c[:label] } == %w[Portfolio Email]
end

check('about cards flag mailto links so they skip target=_blank', failures) do
  cards.map { |c| c[:mailto] } == [false, true]
end

check('home.html.erb renders cards, escapes text, and has no home-page links', failures) do
  html = render('home.html.erb', {
                   heading: 'Test Person',
                   bio_paragraphs: ['Bio line.'],
                   cards: [{ label: 'Q&A <live>', url: 'https://x.com/?a=1&b=2', mailto: false },
                           { label: 'Email', url: 'mailto:x@example.com', mailto: true }]
                 })
  html.include?('class="about-link"') &&
    html.include?('Q&amp;A &lt;live&gt;') &&
    html.include?('href="https://x.com/?a=1&amp;b=2"') &&
    html.include?('Bio line.') &&
    html.scan('target="_blank" rel="noopener"').length == 1 &&
    !html.include?('project-card')
end

check('home page has no project grid and no header link row (the old home is gone)', failures) do
  html = render('home.html.erb', { heading: 'T', bio_paragraphs: ['d'], cards: [] })
  %w[project-grid project-card links-row avatar].none? { |marker| html.include?(marker) }
end

# ---- image buttons ------------------------------------------------------------

def about_row_with_image(name, link, image_url, id, column: 'файл')
  row = about_row(name, link)
  row['id'] = id
  row['properties'][column] = {
    'type' => 'files',
    'files' => [{ 'type' => 'file', 'name' => 'banner.webp', 'file' => { 'url' => image_url } }]
  }
  row
end

check('the image comes from the "файл" column, whatever its case or spacing; Image/File work too', failures) do
  id = '3e19de8a-b2a8-80b6-ac6f-cdc01e57f280'
  ['файл', 'Файл', 'ФАЙЛ', ' файл ', 'Image', 'image', 'File'].all? do |column|
    !row_image_url(about_row_with_image('A', 'https://a.example/', 'https://f.example/x.webp', id, column: column)).nil?
  end
end

check('other files columns and non-files columns named like the image column are ignored', failures) do
  id = '3e19de8a-b2a8-80b6-ac6f-cdc01e57f280'
  other = about_row_with_image('A', 'https://a.example/', 'https://f.example/x.webp', id, column: 'Attachment')
  wrong_type = about_row('B', 'https://b.example/')
  wrong_type['properties']['файл'] = { 'type' => 'rich_text', 'rich_text' => [{ 'plain_text' => 'not a file' }] }
  row_image_url(other).nil? && row_image_url(wrong_type).nil? &&
    row_image_url(about_row('C', 'https://c.example/')).nil?
end

check('an external (pasted-link) image in the column is picked up as well', failures) do
  row = about_row('A', 'https://a.example/')
  row['properties']['файл'] = { 'type' => 'files',
                                'files' => [{ 'type' => 'external', 'name' => 'x', 'external' => { 'url' => 'https://img.example/x.png' } }] }
  row_image_url(row) == 'https://img.example/x.png'
end

check('the image button is a 4:3 picture set into the button with a 0.5rem inset, label below', failures) do
  css = File.read(File.join(ROOT, 'assets/css/style.css'))
  button = css[/\.about-link--image\s*\{[^}]*\}/]
  image = css[/\.about-link-image\s*\{[^}]*\}/]
  label = css[/\.about-link-label\s*\{[^}]*\}/]
  !button.nil? && !image.nil? && !label.nil? &&
    button.include?('flex-direction: column') && button.include?('padding: 0.5rem 0.5rem 0') &&
    button.include?('height: auto') &&
    image.include?('aspect-ratio: 4 / 3') && image.include?('object-fit: cover') &&
    image.include?('border-radius: 0.5rem') && image.include?('width: 100%') &&
    # the label row mirrors a plain button's content (5rem, centered) so the
    # label keeps the same distances; and nothing is overlaid on the image
    label.include?('min-height: 5rem') && label.include?('align-items: center') &&
    !css[/\.about-link-label\s*\{[^}]*\}/].include?('position: absolute')
end

check('a row with an Image gets a downloaded file keyed on the tail of its row id', failures) do
  rows = [about_row_with_image('Shop', 'https://shop.example/', 'https://files.example/a.webp?sig=1',
                               '3e19de8a-b2a8-80b6-ac6f-cdc01e57f280')]
  card = about_cards_from_rows(rows).first
  # the stubbed download_image above returns "/assets/images/notion-<key>.webp"
  card[:image] == '/assets/images/notion-link-cdc01e57f280.webp'
end

check('a row without an Image has no image, even when a Color is set', failures) do
  about_cards_from_rows([about_row('Plain', 'https://p.example/', '#ff6600')]).first[:image].nil?
end

check('different rows never share an image file name', failures) do
  rows = [
    about_row_with_image('One', 'https://1.example/', 'https://f.example/1.webp', '3e19de8a-b2a8-80b6-ac6f-cdc01e57f280'),
    about_row_with_image('Two', 'https://2.example/', 'https://f.example/2.webp', '3e19de8a-b2a8-8017-a606-d3779930d174')
  ]
  images = about_cards_from_rows(rows).map { |c| c[:image] }
  images.uniq.length == 2
end

check('an image button nests the image and a centered label; plain buttons stay a bare label', failures) do
  html = render('home.html.erb', {
                   heading: 'T', bio_paragraphs: [],
                   cards: [{ label: 'With <image>', url: 'https://a.example/', mailto: false, style: nil,
                             image: '/assets/images/notion-link-x.webp' },
                           { label: 'Plain', url: 'https://b.example/', mailto: false, style: nil, image: nil }]
                 })
  html.include?('class="about-link about-link--image"') &&
    html.include?('<img class="about-link-image" src="/assets/images/notion-link-x.webp" alt="" loading="lazy" decoding="async"/>') &&
    html.include?('<span class="about-link-label">With &lt;image&gt;</span>') &&
    html.include?('class="about-link"') &&
    html.include?('>Plain</a>') &&
    html.scan('<img').length == 1
end

check('the colors of an image button still apply (they show through transparent images)', failures) do
  html = render('home.html.erb', {
                   heading: 'T', bio_paragraphs: [],
                   cards: [{ label: 'Tinted', url: 'https://a.example/', mailto: false,
                             style: pill_style(['#ffd400'], true), image: '/assets/images/x.webp' }]
                 })
  html.include?('style="--i: 0; --pill-bg: #ffd400; --pill-fg: #ffffff"') && html.include?('about-link--image')
end

check('redirect_html sends /about visitors to the home page three ways', failures) do
  html = redirect_html('/')
  html.include?('http-equiv="refresh" content="0; url=/"') &&
    html.include?('<link rel="canonical" href="/"/>') &&
    html.include?('location.replace("/")') &&
    html.include?('<a href="/">')
end

check('404.html sends visitors of missing addresses to the home page', failures) do
  File.read(File.join(ROOT, '404.html')) == redirect_html('/')
end

check('only the home page gets the tighter top spacing; project pages keep the shared one', failures) do
  css = File.read(File.join(ROOT, 'assets/css/style.css'))
  home = render('home.html.erb', { heading: 'T', bio_paragraphs: [], cards: [] })
  project = render('project.html.erb', { title: 'T', description: '', intro_paragraphs: [], blocks: [], other_projects: [] })
  base = css[/^\.page\s*\{[^}]*\}/]
  override = css[/\.page\.page--links\s*\{[^}]*\}/]
  home.include?('class="page page--links"') && !project.include?('page--links') &&
    !base.nil? && base.include?('padding: 120px;') &&              # shared rule untouched
    !override.nil? && override.include?('padding-top:') &&          # only the top is overridden...
    !override.include?('padding-bottom') && !override.include?('padding:') # ...never sides or bottom
end

check('the only animation on the home page is the on-load stagger of the buttons (no scroll reveal)', failures) do
  css = File.read(File.join(ROOT, 'assets/css/style.css'))
  home = render('home.html.erb', { heading: 'T', bio_paragraphs: ['d'],
                                   cards: [{ label: 'A', url: 'https://a.example/', mailto: false }] })
  button_rule = css[/\.about-link\s*\{[^}]*\}/]
  !home.include?('reveal') && !home.include?('<script') &&
    button_rule.include?('animation: link-in 300ms ease-out both') &&
    button_rule.include?('animation-delay: calc(var(--i, 0) * 60ms)') &&
    css.include?('@keyframes link-in') &&
    css =~ /prefers-reduced-motion: reduce\)\s*\{\s*\.about-link\s*\{\s*animation: none/
end

check('project pages keep their scroll reveal', failures) do
  html = render('project.html.erb', { title: 'T', description: '', intro_paragraphs: ['x'], blocks: [], other_projects: [] })
  html.include?('reveal') && html.include?('/assets/js/main.js')
end

check('the buttons stack vertically at full width (one under another, 0.75rem apart)', failures) do
  css = File.read(File.join(ROOT, 'assets/css/style.css'))
  list_rule = css[/\.about-links\s*\{[^}]*\}/]
  button_rule = css[/\.about-link\s*\{[^}]*\}/]
  !list_rule.nil? && list_rule.include?('flex-direction: column') && list_rule.include?('gap: 0.75rem') &&
    !list_rule.include?('flex-wrap') &&
    button_rule.include?('height: 5rem') && button_rule.include?('padding: 0 1.5rem') &&
    !button_rule.include?('max-width')
end

check('paragraphs_html keeps only non-empty paragraphs, with inline formatting', failures) do
  blocks = [
    block('paragraph', { 'rich_text' => [rt('First '), rt('bold', bold: true)] }),
    block('heading_3', { 'rich_text' => [rt('ignored')] }),
    block('paragraph', { 'rich_text' => [] }),
    block('paragraph', { 'rich_text' => [rt('Second')] })
  ]
  paragraphs_html(blocks) == ['First <strong>bold</strong>', 'Second']
end

check('the age check is gone for good: no script file and no styles left behind', failures) do
  css = File.read(File.join(ROOT, 'assets/css/style.css'))
  !File.exist?(File.join(ROOT, 'assets/js/age-gate.js')) &&
    !css.include?('age-gate') && !css.include?('age-ok') &&
    Dir.glob(File.join(ROOT, 'templates', '*')).none? { |t| File.read(t).include?('age-gate') }
end

check('the home page opens straight away: no age check markup, class or script', failures) do
  html = render('home.html.erb', { heading: 'T', bio_paragraphs: ['d'], cards: [] })
  html.include?('<html lang="en">') &&
    %w[age-gate has-age-gate data-age Are\ you\ 18].none? { |marker| html.include?(marker) } &&
    !html.include?('<button') && !html.include?('role="dialog"')
end

check('about page shows the Notion heading as <h1> and tab title, with no avatar', failures) do
  html = render('home.html.erb', { heading: 'All my <links>', bio_paragraphs: [], cards: [] })
  html.include?('<title>All my &lt;links&gt;</title>') &&
    html.include?('<h1 class="name">All my &lt;links&gt;</h1>') &&
    !html.include?('avatar')
end

check('the home page loads its stylesheet through a content-versioned URL', failures) do
  html = render('home.html.erb', { heading: 'T', bio_paragraphs: [], cards: [] })
  html =~ %r{href="/assets/css/style\.css\?v=[0-9a-f]{8}"}
end

check('asset_url changes when the file content changes', failures) do
  path = 'assets/.asset_url_probe.tmp'
  full = File.join(ROOT, path)
  File.write(full, 'one')
  first = asset_url(path)
  File.write(full, 'two')
  second = asset_url(path)
  File.delete(full)
  first != second
end

check('about page omits the description block when there is no description', failures) do
  html = render('home.html.erb', { heading: 'T', bio_paragraphs: [], cards: [] })
  !html.include?('class="bio')
end

puts
if failures.empty?
  puts "All checks passed."
else
  puts "#{failures.length} check(s) failed:"
  failures.each { |f| puts "  - #{f}" }
  exit 1
end

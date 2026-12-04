#!/usr/bin/env ruby
# Offline smoke test for sync_notion.rb and the site's files, using synthetic
# Notion API shapes instead of a real workspace.
# Run with: ruby scripts/test_sync_notion.rb

require 'stringio'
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

def block(type, data)
  { 'id' => "id-#{rand(1_000_000)}", 'type' => type, type => data }
end

# stub network image download so the test runs fully offline
def download_image(_url, stable_key)
  "/assets/images/notion-#{stable_key}.webp"
end

def about_row(name, link, color = nil, white: nil)
  props = {
    'Name' => { 'type' => 'title', 'title' => [{ 'plain_text' => name }] },
    'Link' => { 'type' => 'rich_text', 'rich_text' => link ? [{ 'plain_text' => link }] : [] }
  }
  props['Color'] = { 'type' => 'rich_text', 'rich_text' => [{ 'plain_text' => color }] } if color
  props['White'] = { 'type' => 'checkbox', 'checkbox' => white } unless white.nil?
  { 'properties' => props }
end

def about_row_with_image(name, link, image_url, id, column: 'файл')
  row = about_row(name, link)
  row['id'] = id
  row['properties'][column] = {
    'type' => 'files',
    'files' => [{ 'type' => 'file', 'name' => 'banner.webp', 'file' => { 'url' => image_url } }]
  }
  row
end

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

def site_file(path)
  File.read(File.join(ROOT, path), encoding: 'utf-8')
end

def home(heading: 'T', bio: [], cards: [])
  render('home.html.erb', { heading: heading, bio_paragraphs: bio, cards: cards })
end

# ---- rich text ---------------------------------------------------------------

check('plain text passes through escaped', failures) do
  rich_text_to_html([rt('A & B')]) == 'A &amp; B'
end

check('italic wraps in <em>', failures) do
  rich_text_to_html([rt('word', italic: true)]) == '<em>word</em>'
end

check('link wraps in <a href>', failures) do
  rich_text_to_html([rt('click', href: 'https://x.com')]) == '<a href="https://x.com">click</a>'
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

# ---- button colors -----------------------------------------------------------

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
  pill_style(['#ffd400'], false) == '--pill-bg: #ffd400; --pill-fg: #000000' &&
    pill_style(['#ff0000', '#0000ff'], false).start_with?('--pill-bg: linear-gradient(to right, #ff0000, #0000ff);')
end

check('pill_style: label color is only what the White checkbox says, never guessed from the fill', failures) do
  pill_style(['#111111'], false).include?('--pill-fg: #000000') &&
    pill_style(['#ffd400'], true).include?('--pill-fg: #ffffff') &&
    pill_style(nil, false).nil? && pill_style(nil, true) == '--pill-fg: #ffffff'
end

check('about_cards_from_rows: Color paints, White ticks the label white, both are independent', failures) do
  rows = [
    about_row('Plain', 'https://a.example/'),
    about_row('Plain white', 'https://a2.example/', white: true),
    about_row('Solid', 'https://b.example/', '#ff6600'),
    about_row('Solid white', 'https://b2.example/', '#001a66', white: true),
    about_row('Broken', 'https://d.example/', 'orange')
  ]
  result = nil
  capture_streams { result = about_cards_from_rows(rows) }
  styles = result.map { |c| c[:style] }
  styles[0].nil? && styles[1] == '--pill-fg: #ffffff' &&
    styles[2] == '--pill-bg: #ff6600; --pill-fg: #000000' &&
    styles[3] == '--pill-bg: #001a66; --pill-fg: #ffffff' && styles[4].nil?
end

check('an invalid Color is reported on stderr instead of failing', failures) do
  _out, err = capture_streams { about_cards_from_rows([about_row('Broken', 'https://d.example/', 'orange')]) }
  err.include?('ignoring invalid Color') && err.include?('Broken')
end

check('rows missing a label or link are skipped; mailto links are flagged', failures) do
  cards = about_cards_from_rows([
                                  about_row('Portfolio', 'https://pozdnovato.com/'),
                                  about_row('Email', 'mailto:me@example.com'),
                                  about_row('Draft with no link', nil),
                                  about_row('', 'https://example.com/no-label')
                                ])
  cards.map { |c| c[:label] } == %w[Portfolio Email] && cards.map { |c| c[:mailto] } == [false, true]
end

# ---- image buttons ------------------------------------------------------------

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

check('image files are keyed on the tail of the row id, so rows never share a name', failures) do
  rows = [
    about_row_with_image('One', 'https://1.example/', 'https://f.example/1.webp', '3e19de8a-b2a8-80b6-ac6f-cdc01e57f280'),
    about_row_with_image('Two', 'https://2.example/', 'https://f.example/2.webp', '3e19de8a-b2a8-8017-a606-d3779930d174')
  ]
  about_cards_from_rows(rows).map { |c| c[:image] } ==
    ['/assets/images/notion-link-cdc01e57f280.webp', '/assets/images/notion-link-d3779930d174.webp']
end

# ---- the home page -------------------------------------------------------------

check('buttons are escaped, carry their load-order index and colors, and open in a new tab unless mailto', failures) do
  html = home(bio: ['Bio line.'],
              cards: [{ label: 'Q&A <live>', url: 'https://x.com/?a=1&b=2', mailto: false },
                      { label: 'Email', url: 'mailto:x@example.com', mailto: true, style: pill_style(['#ffd400'], false) }])
  html.include?('Q&amp;A &lt;live&gt;') && html.include?('href="https://x.com/?a=1&amp;b=2"') &&
    html.include?('Bio line.') && html.include?('style="--i: 0"') &&
    html.include?('style="--i: 1; --pill-bg: #ffd400; --pill-fg: #000000"') &&
    html.scan('target="_blank" rel="noopener"').length == 1
end

check('an image button nests the image and a label; plain buttons stay a bare label', failures) do
  html = home(cards: [{ label: 'With <image>', url: 'https://a.example/', mailto: false,
                        image: '/assets/images/notion-link-x.webp' },
                      { label: 'Plain', url: 'https://b.example/', mailto: false }])
  html.include?('class="about-link about-link--image"') &&
    html.include?('<img class="about-link-image" src="/assets/images/notion-link-x.webp" alt="" loading="lazy" decoding="async"/>') &&
    html.include?('<span class="about-link-label">With &lt;image&gt;</span>') &&
    html.include?('>Plain</a>') && html.scan('<img').length == 1
end

check('the Notion heading is the <h1> and tab title; no description block when there is none', failures) do
  html = home(heading: 'All my <links>')
  html.include?('<title>All my &lt;links&gt;</title>') &&
    html.include?('<h1 class="name">All my &lt;links&gt;</h1>') && !html.include?('class="bio')
end

check('the home page loads no scripts and its stylesheet through a content-versioned URL', failures) do
  html = home
  !html.include?('<script') && html =~ %r{href="/assets/css/style\.css\?v=[0-9a-f]{8}"}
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

# ---- styles --------------------------------------------------------------------

check('the buttons stack at full width, 5rem tall, 0.75rem apart', failures) do
  css = site_file('assets/css/style.css')
  list_rule = css[/\.about-links\s*\{[^}]*\}/]
  button_rule = css[/\.about-link\s*\{[^}]*\}/]
  list_rule.include?('flex-direction: column') && list_rule.include?('gap: 0.75rem') &&
    button_rule.include?('height: 5rem') && button_rule.include?('padding: 0 1.5rem')
end

check('hover only adds the outline; the label color never changes', failures) do
  hover = site_file('assets/css/style.css')[/\.about-link:hover,\s*\.about-link:focus-visible\s*\{[^}]*\}/]
  hover.include?('outline-color: var(--accent)') && hover.scan(/(?<![-\w])color:/).empty?
end

check('the image button is a 4:3 picture with a 0.5rem inset and the label below', failures) do
  css = site_file('assets/css/style.css')
  button = css[/\.about-link--image\s*\{[^}]*\}/]
  image = css[/\.about-link-image\s*\{[^}]*\}/]
  label = css[/\.about-link-label\s*\{[^}]*\}/]
  button.include?('padding: 0.5rem 0.5rem 0') && image.include?('aspect-ratio: 4 / 3') &&
    image.include?('border-radius: 0.5rem') && label.include?('min-height: 5rem')
end

check('the only animation is the on-load stagger of the buttons', failures) do
  css = site_file('assets/css/style.css')
  button = css[/\.about-link\s*\{[^}]*\}/]
  button.include?('animation: link-in 300ms ease-out both') &&
    button.include?('animation-delay: calc(var(--i, 0) * 60ms)') &&
    css.include?('@keyframes link-in') && !css.include?('.reveal')
end

# ---- nothing but the home page ---------------------------------------------------

check('the only pages are index.html and 404.html', failures) do
  Dir.glob('**/*.html', base: ROOT).sort == ['404.html', 'index.html']
end

check('404.html sends visitors of missing addresses to the home page', failures) do
  site_file('404.html') == redirect_html('/') &&
    redirect_html('/').include?('http-equiv="refresh" content="0; url=/"') &&
    redirect_html('/').include?('location.replace("/")')
end

check('nothing of the old portfolio or the age check is left', failures) do
  css = site_file('assets/css/style.css')
  Dir.glob('*', base: File.join(ROOT, 'templates')) == ['home.html.erb'] &&
    !File.exist?(File.join(ROOT, 'assets/js')) &&
    %w[.project- .case- .lightbox .more-projects age-gate].none? { |marker| css.include?(marker) }
end

check('the workflow commits only what the sync generates', failures) do
  workflow = site_file('.github/workflows/notion-sync.yml')
  workflow.include?('git add -A -- index.html assets/images') && !workflow.include?('PROJECTS')
end

puts
if failures.empty?
  puts "All checks passed."
else
  puts "#{failures.length} check(s) failed:"
  failures.each { |f| puts "  - #{f}" }
  exit 1
end

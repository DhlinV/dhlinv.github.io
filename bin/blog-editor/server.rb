# frozen_string_literal: true

# Local blog editor. Run it with bin/write, then write in the browser.
#
# Drafts live in _drafts/ (ignored by git). Publishing moves a draft to _posts/,
# commits only that post and the images it uses, and pushes to main.
# Previews are rendered by Jekyll itself, with the site's real layout.

require "jekyll"
require "webrick"
require "json"
require "yaml"
require "date"
require "digest"
require "open3"
require "net/http"
require "fileutils"

ROOT = File.expand_path("../..", __dir__)
HOST = "127.0.0.1"
PORT = Integer(ENV.fetch("PORT", "4100"))
BRANCH = "main"
IMAGE_DIR = "assets/img/blog"
MAX_UPLOAD = 50 * 1024 * 1024
UPLOAD_TYPES = %w[.png .jpg .jpeg .gif .webp .svg .mp4 .webm].freeze
FIELDS = %w[title date description featured author hero hero_alt links].freeze

# An error whose message is shown to the writer.
class UserError < StandardError
  attr_reader :status, :extra

  def initialize(message, status: 422, **extra)
    super(message)
    @status = status
    @extra = extra
  end
end

# Reads and writes the Markdown files.
class Posts
  ID = %r!\A_(drafts|posts)/[A-Za-z0-9][A-Za-z0-9._-]*\.(md|markdown)\z!.freeze

  def initialize(excluded)
    @excluded = excluded
  end

  def path(id)
    raise UserError.new("That post doesn't exist.", :status => 404) unless id.to_s.match?(ID)

    full = File.join(ROOT, id)
    raise UserError.new("That post doesn't exist any more.", :status => 404) unless File.file?(full)

    full
  end

  def ids
    Dir.chdir(ROOT) { Dir["_drafts/*.{md,markdown}", "_posts/*.{md,markdown}"] }
      .select { |id| id.match?(ID) && @excluded.none? { |prefix| id.start_with?(prefix) } }
  end

  def draft?(id)
    id.start_with?("_drafts/")
  end

  def slug(id)
    File.basename(id, ".*").sub(%r!\A\d{4}-\d{2}-\d{2}-!, "")
  end

  def load(id)
    raw = File.read(path(id), :encoding => "utf-8")
    data = {}
    body = raw
    if raw =~ Jekyll::Document::YAML_FRONT_MATTER_REGEXP
      body = Regexp.last_match.post_match
      data = YAML.safe_load(Regexp.last_match(1), :permitted_classes => [Date, Time], :aliases => true) || {}
    end
    { :data => data, :body => body.sub(%r!\A\s*\n!, ""), :version => Digest::SHA1.hexdigest(raw) }
  rescue Psych::Exception => e
    raise UserError, "The settings at the top of #{id} can't be read: #{e.message}"
  end

  def date_string(value)
    value.respond_to?(:strftime) ? value.strftime("%Y-%m-%d") : value.to_s[0, 10]
  end

  def save(id, fields, body, slug, version, force)
    current = id ? load(id) : { :data => {}, :version => nil }
    if id && !force && version != current[:version]
      raise UserError.new("This post was changed outside the editor.", :status => 409)
    end

    content = serialize(merge(current[:data], fields), body)
    if id.nil?
      id = free_draft(slug)
    elsif draft?(id) && clean_slug(slug) != slug(id)
      renamed = free_draft(slug, id)
      File.rename(File.join(ROOT, id), File.join(ROOT, renamed)) unless renamed == id
      id = renamed
    end
    write(id, content)
    id
  end

  def set_date(id, date)
    post = load(id)
    write(id, serialize(order(post[:data].merge("date" => date)), post[:body]))
  end

  def clean_slug(text)
    slug = text.to_s.downcase.gsub(%r![^a-z0-9]+!, "-").gsub(%r!\A-+|-+\z!, "")[0, 80].to_s.sub(%r!-+\z!, "")
    slug.empty? ? "untitled" : slug
  end

  def free_draft(slug, own = nil)
    base = clean_slug(slug)
    name = "_drafts/#{base}.md"
    n = 2
    while name != own && File.exist?(File.join(ROOT, name))
      name = "_drafts/#{base}-#{n}.md"
      n += 1
    end
    name
  end

  def write(id, content)
    full = File.join(ROOT, id)
    FileUtils.mkdir_p(File.dirname(full))
    temp = File.join(File.dirname(full), ".#{File.basename(full)}.tmp")
    File.write(temp, content)
    File.rename(temp, full)
  end

  private

  # Keeps settings the editor doesn't know about, such as toc or citation.
  def merge(data, fields)
    merged = data.dup
    FIELDS.each do |key|
      value = clean_field(key, fields[key], data)
      value.nil? ? merged.delete(key) : merged[key] = value
    end
    order(merged)
  end

  def order(data)
    FIELDS.select { |k| data.key?(k) }.to_h { |k| [k, data[k]] }.merge(data)
  end

  def clean_field(key, value, data)
    case key
    when "featured" then value == true ? true : nil
    when "links" then clean_links(value)
    when "date"
      return nil if value.to_s.empty?
      return data["date"] if data["date"] && date_string(data["date"]) == value

      begin
        Date.strptime(value, "%Y-%m-%d")
      rescue Date::Error
        raise UserError, "That date isn't valid."
      end
    else
      text = value.to_s.gsub(%r!\s+!, " ").strip
      text.empty? ? nil : text
    end
  end

  def clean_links(links)
    cleaned = Array(links).map do |link|
      %w[label text url].to_h { |k| [k, link[k].to_s.strip] }.reject { |_, v| v.empty? }
    end
    cleaned.reject! { |link| link["url"].nil? }
    cleaned.empty? ? nil : cleaned
  end

  def serialize(data, body)
    yaml = data.empty? ? "---\n" : data.to_yaml(:line_width => -1)
    "#{yaml}---\n\n#{body.to_s.gsub("\r\n", "\n").rstrip}\n"
  end
end

# Runs git without ever waiting for a password prompt.
module Git
  ENVIRONMENT = { "GIT_TERMINAL_PROMPT" => "0", "GIT_SSH_COMMAND" => "ssh -o BatchMode=yes -o ConnectTimeout=15" }.freeze
  NETWORK = %w[-c http.lowSpeedLimit=1000 -c http.lowSpeedTime=20].freeze

  module_function

  def run(*args)
    out, status = Open3.capture2e(ENVIRONMENT, "git", *args, :chdir => ROOT)
    [out.strip, status.success?]
  end

  def run!(*args)
    out, ok = run(*args)
    raise UserError, "Git reported a problem: #{out}" unless ok

    out
  end

  def lines(*args)
    run!(*args).split("\n")
  end

  def fetch
    out, ok = run(*NETWORK, "fetch", "--quiet", "origin", BRANCH)
    raise UserError, "Couldn't reach GitHub. Your post is still saved on this computer. (#{out})" unless ok
  end

  def push
    run(*NETWORK, "push", "origin", BRANCH)
  end

  # Commits not on GitHub yet that touch anything besides these paths.
  def ahead_besides(*paths)
    lines("log", "--format=%s", "origin/#{BRANCH}..HEAD", "--", ".", *paths.map { |path| ":(exclude)#{path}" })
  end

  def on_github?(path)
    run("cat-file", "-e", "origin/#{BRANCH}:#{path}").last
  end

  def behind?
    !lines("rev-list", "HEAD..origin/#{BRANCH}").empty?
  end

  # Paths that differ from what is on GitHub, as far as this computer knows.
  def unpublished(*paths)
    changed = lines("-c", "core.quotePath=false", "status", "--porcelain", "--untracked-files=all", "--", *paths)
      .map { |line| line.sub(%r!\A\s*\S+\s+!, "") }
    changed | lines("-c", "core.quotePath=false", "diff", "--name-only", "origin/#{BRANCH}..HEAD", "--", *paths)
  end
end

class Editor
  attr_reader :site

  def initialize
    Jekyll.logger.log_level = :error
    @site = Jekyll::Site.new(Jekyll.configuration(
                               "source" => ROOT, "destination" => File.join(ROOT, "_site"), "quiet" => true,
                               "sass" => { "silence_deprecations" => %w[import global-builtin color-functions] }
                             ))
    @site.process
    @posts = Posts.new(@site.config["exclude"].select { |p| p.start_with?("_posts/") })
    @files = Mutex.new
    @git = Mutex.new
  end

  def list
    unpublished = Git.unpublished("_posts")
    items = @files.synchronize { @posts.ids.map { |id| summary(id, unpublished) } }
    {
      :posts  => items.sort_by { |p| p[:sort] }.reverse,
      :author => [@site.config["first_name"], @site.config["last_name"]].compact.join(" "),
    }
  end

  def show(id)
    @files.synchronize { details(id) }
  end

  def save(input)
    @files.synchronize do
      id = @posts.save(input["id"], input["fields"] || {}, input["body"], input["slug"], input["version"], input["force"])
      details(id)
    end
  end

  def preview(id)
    @files.synchronize do
      doc = Jekyll::Document.new(@posts.path(id), :site => @site, :collection => @site.posts)
      doc.read
      doc.output = Jekyll::Renderer.new(@site, doc).run
      doc.trigger_hooks(:post_render)
      doc.output
    end
  rescue Liquid::Error => e
    raise UserError, "The preview is paused: #{e.message}"
  end

  def upload(name, data)
    ext = File.extname(name.to_s).downcase
    unless UPLOAD_TYPES.include?(ext)
      raise UserError, "#{ext.empty? ? "That file type" : ext} isn't supported. Use PNG, JPG, GIF, WebP, SVG, MP4 or WebM."
    end
    raise UserError, "That file is empty." if data.nil? || data.empty?
    raise UserError, "That file is over 50 MB. Make it smaller first." if data.bytesize > MAX_UPLOAD

    base = @posts.clean_slug(File.basename(name, ".*"))
    @files.synchronize do
      FileUtils.mkdir_p(File.join(ROOT, IMAGE_DIR))
      file = "#{base}#{ext}"
      n = 2
      while File.exist?(full = File.join(ROOT, IMAGE_DIR, file)) && File.binread(full) != data
        file = "#{base}-#{n}#{ext}"
        n += 1
      end
      File.binwrite(full, data)
      { :url => "/#{IMAGE_DIR}/#{file}" }
    end
  end

  def trash(id)
    raise UserError, "Unpublish this post before deleting it." unless @posts.draft?(id)

    @files.synchronize do
      from = @posts.path(id)
      dir = File.join(ROOT, "_drafts", ".trash")
      FileUtils.mkdir_p(dir)
      FileUtils.mv(from, File.join(dir, "#{Time.now.strftime("%Y%m%d-%H%M%S")}-#{File.basename(from)}"))
    end
    {}
  end

  # What publishing would do: problems block it, warnings don't.
  def check(id)
    @git.synchronize { examine(id) }
  end

  def publish(id, version)
    @git.synchronize do
      result = examine(id)
      raise UserError, result[:problems].join(" ") unless result[:problems].empty?

      original = id
      title = nil
      @files.synchronize do
        post = @posts.load(id)
        raise UserError.new("This post changed while publishing. Try again.", :status => 409) if post[:version] != version

        title = post[:data]["title"]
        id = move_to_posts(id, post) if @posts.draft?(id)
      end
      begin
        verb = Git.on_github?(id) ? "Update" : "Add"
        commit("#{verb} blog post: #{title}", [id, *result[:images]])
      rescue UserError
        @files.synchronize { File.rename(File.join(ROOT, id), File.join(ROOT, original)) } if id != original
        raise
      end
      push(id)
    end
  end

  def unpublish(id)
    raise UserError, "This post isn't published." if @posts.draft?(id)

    @git.synchronize do
      require_ready
      title, draft = @files.synchronize do
        post = @posts.load(id)
        target = @posts.free_draft(@posts.slug(id))
        FileUtils.mkdir_p(File.join(ROOT, "_drafts"))
        File.rename(File.join(ROOT, id), File.join(ROOT, target))
        [post[:data]["title"], target]
      end
      begin
        commit("Unpublish blog post: #{title}", [id]) if Git.run("ls-files", "--error-unmatch", "--", id).last
      rescue UserError
        @files.synchronize { File.rename(File.join(ROOT, draft), File.join(ROOT, id)) }
        raise
      end
      push(draft)
    end
  end

  def live(id)
    uri = URI("#{public_url(id)}?t=#{Time.now.to_i}")
    response = Net::HTTP.start(uri.host, uri.port, :use_ssl => uri.scheme == "https", :open_timeout => 5, :read_timeout => 5) do |http|
      http.head(uri.request_uri)
    end
    { :live => response.code == "200" }
  rescue SystemCallError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError
    { :live => false }
  end

  private

  def summary(id, unpublished)
    post = @posts.load(id)
    data = post[:data]
    date = data["date"] ? @posts.date_string(data["date"]) : id[%r!\d{4}-\d{2}-\d{2}!]
    {
      :id => id, :title => data["title"].to_s, :description => data["description"].to_s,
      :date => date, :featured => data["featured"] == true,
      :status => status(id, unpublished),
      :sort => @posts.draft?(id) ? File.mtime(File.join(ROOT, id)).strftime("%Y-%m-%dT%H:%M:%S") : date.to_s
    }
  rescue UserError => e
    { :id => id, :title => id, :description => e.message, :status => "broken", :sort => "" }
  end

  def details(id)
    post = @posts.load(id)
    fields = FIELDS.to_h { |k| [k, post[:data][k]] }
    fields["date"] = @posts.date_string(fields["date"]) if fields["date"]
    {
      :id => id, :slug => @posts.slug(id), :version => post[:version], :fields => fields,
      :body => post[:body], :url => public_url(id), :status => status(id, @posts.draft?(id) ? [] : Git.unpublished(id))
    }
  end

  def status(id, unpublished)
    return "draft" if @posts.draft?(id)

    unpublished.include?(id) ? "changed" : "published"
  end

  def public_url(id)
    data = @posts.load(id)[:data]
    date = data["date"] ? @posts.date_string(data["date"]) : id[%r!\d{4}-\d{2}-\d{2}!]
    year = date ? date[0, 4] : Date.today.year
    "#{@site.config["url"]}#{@site.config["baseurl"]}/blog/#{year}/#{@posts.slug(id)}/"
  end

  def require_ready
    branch = Git.run!("rev-parse", "--abbrev-ref", "HEAD")
    raise UserError, "The website folder is on the branch \"#{branch}\". Switch to \"#{BRANCH}\" first." if branch != BRANCH

    Git.fetch
    raise UserError, "GitHub has newer changes than this computer. Run \"git pull\" in the website folder, then try again." if Git.behind?
  end

  def examine(id)
    post = @posts.load(id)
    data = post[:data]
    problems = []
    warnings = []
    begin
      require_ready
    rescue UserError => e
      problems << e.message
    end
    problems << "Add a title." if data["title"].to_s.strip.empty?
    problems << "Write something in the post." if post[:body].strip.empty?
    begin
      preview(id)
    rescue UserError => e
      problems << e.message
    end

    images, missing = images_in(post)
    missing.each { |path| warnings << "This file is missing, so it won't show: /#{path}" }
    date = data["date"] ? Date.parse(@posts.date_string(data["date"])) : Date.today
    warnings << "It's dated #{date.strftime("%B %-d, %Y")}, so it stays hidden until the site is next updated after that day." if date > Date.today
    if @posts.draft?(id)
      target = "_posts/#{date}-#{@posts.slug(id)}.md"
      problems << "Another post already uses this date and web address. Change the web address." if File.exist?(File.join(ROOT, target))
    end
    if problems.empty?
      ahead = Git.ahead_besides(id, *images)
      pending = @posts.draft?(id) || !Git.unpublished(id, *images).empty?
      problems << "Everything in this post is already published." unless pending
      warnings << "These earlier commits haven't been pushed and will go live too: #{ahead.join("; ")}" unless ahead.empty?
    end
    {
      :first => !Git.on_github?(id), :problems => problems, :warnings => warnings, :images => images, :url => public_url(id),
      :date => date.strftime("%B %-d, %Y"), :title => data["title"]
    }
  end

  def images_in(post)
    text = "#{post[:data]["hero"]}\n#{post[:body]}"
    text.scan(%r!/(#{Regexp.escape(IMAGE_DIR)}/[A-Za-z0-9._-]+)!).flatten.uniq
      .partition { |path| File.file?(File.join(ROOT, path)) }
  end

  def move_to_posts(id, post)
    @posts.set_date(id, Date.today) unless post[:data]["date"]
    date = @posts.date_string(@posts.load(id)[:data]["date"])
    target = "_posts/#{date}-#{@posts.slug(id)}.md"
    File.rename(File.join(ROOT, id), File.join(ROOT, target))
    target
  end

  # Commits these paths and nothing else, even if other files are staged.
  def commit(message, paths)
    Git.run!("add", "--all", "--", *paths)
    return if Git.run("diff", "--cached", "--quiet", "HEAD", "--", *paths).last

    out, ok = Git.run("commit", "--quiet", "-m", message, "--", *paths)
    return if ok

    Git.run("reset", "--quiet", "--", *paths)
    raise UserError, "The post couldn't be committed: #{out}"
  end

  def push(id)
    out, ok = Git.push
    return details(id) if ok

    raise UserError.new("The change is saved on this computer but couldn't be sent to GitHub. Check your connection and try again. (#{out})",
                        :id => id)
  end
end

# Connects the browser to the editor.
class Api < WEBrick::HTTPServlet::AbstractServlet
  def initialize(server, editor)
    super(server)
    @editor = editor
  end

  def do_GET(req, res)
    respond(req, res) do |id|
      case req.path
      when "/api/posts" then @editor.list
      when "/api/post" then @editor.show(id)
      when "/api/check" then @editor.check(id)
      when "/api/live" then @editor.live(id)
      end
    end
  end

  def do_POST(req, res)
    respond(req, res) do |id|
      next @editor.upload(req.query_string.to_s[%r!name=([^&]*)!, 1].then { |n| WEBrick::HTTPUtils.unescape(n.to_s).force_encoding("utf-8").scrub("-") }, req.body) if req.path == "/api/upload"

      input = JSON.parse(req.body.to_s.dup.force_encoding("utf-8"))
      case req.path
      when "/api/save" then @editor.save(input)
      when "/api/publish" then @editor.publish(id || input["id"], input["version"])
      when "/api/unpublish" then @editor.unpublish(input["id"])
      when "/api/trash" then @editor.trash(input["id"])
      end
    end
  end

  private

  # Other websites can't send this header, so they can't use the editor.
  def respond(req, res)
    res["Content-Type"] = "application/json; charset=utf-8"
    res["Cache-Control"] = "no-store"
    raise UserError.new("Not allowed.", :status => 403) unless req["X-Blog-Editor"] == "1"

    id = req.request_method == "GET" ? req.query["id"]&.to_s : nil
    result = yield(id)
    raise UserError.new("Not found.", :status => 404) if result.nil?

    res.body = JSON.generate(result)
  rescue UserError => e
    res.status = e.status
    res.body = JSON.generate({ :error => e.message }.merge(e.extra))
  rescue StandardError => e
    warn "#{e.class}: #{e.message}\n  #{e.backtrace.first(8).join("\n  ")}"
    res.status = 500
    res.body = JSON.generate(:error => "Something went wrong in the editor: #{e.message}")
  end
end

if $PROGRAM_NAME == __FILE__
  address = "http://#{HOST}:#{PORT}/write"
  begin
    server = WEBrick::HTTPServer.new(
      :BindAddress => HOST, :Port => PORT, :AccessLog => [], :Logger => WEBrick::Log.new($stderr, WEBrick::Log::ERROR),
      :DocumentRoot => nil,
      # Refuse requests that reach this computer under another site's name.
      :RequestCallback => lambda do |req, _res|
        raise WEBrick::HTTPStatus::Forbidden, "Not allowed." unless [HOST, "localhost"].include?(req.host)
      end
    )
  rescue Errno::EADDRINUSE
    abort "Something is already running on port #{PORT}. If it's the editor, open #{address}. Otherwise run: PORT=4101 bin/write"
  end

  puts "Preparing the preview..."
  editor = Editor.new
  server.mount("/", WEBrick::HTTPServlet::FileHandler, File.join(ROOT, "_site"))
  server.mount("/#{IMAGE_DIR}", WEBrick::HTTPServlet::FileHandler, File.join(ROOT, IMAGE_DIR))
  server.mount("/api", Api, editor)
  server.mount_proc("/write") do |_req, res|
    res["Content-Type"] = "text/html; charset=utf-8"
    res["Cache-Control"] = "no-store"
    res.body = File.read(File.join(__dir__, "editor.html"), :encoding => "utf-8")
  end
  server.mount_proc("/preview") do |req, res|
    res["Cache-Control"] = "no-store"
    res["Content-Type"] = "text/html; charset=utf-8"
    res.body = editor.preview(req.query["id"].to_s)
  rescue UserError => e
    res.status = e.status
    res["Content-Type"] = "text/plain; charset=utf-8"
    res.body = e.message
  end

  %w[INT TERM].each { |signal| trap(signal) { server.shutdown } }
  puts "Blog editor: #{address}\nPress Ctrl+C to stop."
  opener = RUBY_PLATFORM.include?("darwin") ? "open" : "xdg-open"
  if !ARGV.include?("--no-open") && system("command -v #{opener} > /dev/null 2>&1")
    Process.detach(spawn(opener, address, %i[out err] => File::NULL))
  end
  server.start
end

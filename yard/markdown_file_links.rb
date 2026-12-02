module MarkdownFileLinks
  def resolve_links(text)
    html = super.gsub(/href="(?![a-z][a-z0-9+.-]*:|\/|#)([^"#]+\.md)(?:#([^"]*))?"/i) do
      link = $&
      target, anchor = $1, $2
      dir = @file ? File.dirname(@file.filename) : "."
      path = File.expand_path(target, "/" + dir).delete_prefix("/")
      file = options.files.find { |f| f.filename == path }
      if file
        %(href="#{url_for_file(file, anchor && heading_id_for(file, anchor))}")
      else
        log.warn "Cannot find #{path} for link #{link}"
        link
      end
    end
    return html unless @file.is_a?(YARD::CodeObjects::ExtraFileObject)
    html.gsub(/href="#([^"]+)"/) do
      id = heading_id_for(@file, $1, fallback: nil)
      id ? %(href="##{id}") : $&
    end
  end

  private

    def heading_id_for(file, anchor, fallback: anchor)
      heading = file.contents.scan(/^\#{1,6}[ \t]+(.+?)[ \t]*$/).flatten.find do |text|
        text.downcase.gsub(/[^\w\s-]/, "").strip.tr(" ", "-") == anchor
      end
      heading ? heading.gsub(/\W/, "_") : fallback
    end
end

YARD::Templates::Template.extra_includes << proc { |options| MarkdownFileLinks if options.format == :html }

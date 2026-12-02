# frozen_string_literal: true

# Rewrites the feature, optimized feature and hyperparameter sections of the config file with the optimized values.

class Ltr::Optimize::UpdateConfig
  extend Ltr::Callable

  SEARCH_TIME_FEATURES = %w[search_time_features].freeze
  OPTIMIZED_FEATURES = %w[optimized_features].freeze
  FEATURE_STORE_FEATURES = %w[feature_store features].freeze
  HYPERPARAMETERS = %w[model hyperparameters].freeze
  ONE_LINE_VALUE = /(?:\s*(?:\[[^\]]*\]|\{[^}]*\}))?\s*\z/
  PATTERNS = {
    SEARCH_TIME_FEATURES => /\Asearch_time_features:#{ONE_LINE_VALUE}/,
    OPTIMIZED_FEATURES => /\Aoptimized_features:#{ONE_LINE_VALUE}/,
    FEATURE_STORE_FEATURES => /\A\s{2}features:#{ONE_LINE_VALUE}/,
    HYPERPARAMETERS => /\A\s{2}hyperparameters:#{ONE_LINE_VALUE}/,
  }.freeze
  KEY_LINES = {
    SEARCH_TIME_FEATURES => "search_time_features:",
    OPTIMIZED_FEATURES => "optimized_features:",
    FEATURE_STORE_FEATURES => "  features:",
    HYPERPARAMETERS => "  hyperparameters:",
  }.freeze
  EMPTY_VALUES = {
    SEARCH_TIME_FEATURES => "[]",
    OPTIMIZED_FEATURES => "[]",
    FEATURE_STORE_FEATURES => "[]",
    HYPERPARAMETERS => "{}",
  }.freeze

  # `paths` limits the rewrite to those sections. A section the file lacks is added.
  def initialize(config, paths:)
    @config = config
    @paths = paths
  end

  # Rewrites the `search_time_features`, `optimized_features`, `feature_store.features` and `model.hyperparameters` sections of `config.writable_config_path` from the config object.
  # It matches lines, not YAML. Comments inside a section and sibling keys after it are kept.
  # An empty list is written as `[]` and an empty hash as `{}`. A nil list counts as empty.
  # A missing section goes under its parent key. A missing parent or top-level key goes at the end of the file.
  # Raises `Ltr::ConfigurationError` for a hash or array hyperparameter, a parent with a value on its line such as `model: {}`, or a parent whose children are not indented by two spaces.
  # Raises `ArgumentError` for a nil hyperparameter. Nothing is written when it raises.
  def call
    target_path = config.writable_config_path
    content = File.read(target_path)
    updated_content = replace_sections(content)
    File.write(target_path, updated_content)
  end

  private

    attr_reader :config, :paths

    def replace_sections(content)
      lines = content.split("\n")
      new_lines = []
      found = []
      line_index = 0

      while line_index < lines.length
        line = lines[line_index]
        path = paths.find { |candidate| line.match?(PATTERNS.fetch(candidate)) }

        if path
          found << path
          line_index = replace_section(lines, new_lines, line_index, path)
        else
          new_lines << line
          line_index += 1
        end
      end

      add_missing_sections(new_lines, paths - found)
      new_lines.join("\n") + "\n"
    end

    def section_content(path)
      case path
      when SEARCH_TIME_FEATURES, OPTIMIZED_FEATURES
        Array(config.public_send(path.first)).map { |feature| "  - #{format_yaml_value("feature", feature)}" }
      when FEATURE_STORE_FEATURES
        Array(config.feature_store_features).map { |feature| "    - #{format_yaml_value("feature", feature)}" }
      when HYPERPARAMETERS
        config.hyperparameters.to_h.map do |key, value|
          raise ArgumentError, "`#{HYPERPARAMETERS.join(".")}.#{key}` is nil. Write `false` or `[]` to clear it." if value.nil?

          "    #{key}: #{format_yaml_value(key, value)}"
        end
      end
    end

    def key_line(path, content)
      content.empty? ? "#{KEY_LINES.fetch(path)} #{EMPTY_VALUES.fetch(path)}" : KEY_LINES.fetch(path)
    end

    def add_missing_sections(new_lines, missing_paths)
      missing_paths.each do |path|
        content = section_content(path)
        section = [key_line(path, content), *content]
        parent_index = parent_index(new_lines, path.first) if path.length > 1

        if parent_index
          new_lines.insert(parent_index + 1, *section)
        else
          new_lines << "" unless new_lines.empty? || new_lines.last.empty?
          new_lines.concat((path.length > 1) ? ["#{path.first}:", *section] : section)
        end
      end
    end

    def parent_index(lines, parent)
      index = lines.index { |line| line.match?(/\A#{Regexp.escape(parent)}:\s*(#.*)?\z/) }
      unless index
        if lines.any? { |line| line.match?(/\A#{Regexp.escape(parent)}:/) }
          raise Ltr::ConfigurationError, "`#{parent}` must be a block mapping to add a section to it"
        end

        return
      end

      child = lines[(index + 1)..].find { |line| !line.strip.empty? && !comment?(line) }
      if child && indent_of(child) > 0 && indent_of(child) != 2
        raise Ltr::ConfigurationError, "`#{parent}` children must be indented by 2 spaces to add a section to it"
      end

      index
    end

    def replace_section(lines, new_lines, key_index, path)
      end_index = section_end(lines, key_index)
      content = section_content(path)
      new_lines << key_line(path, content)
      new_lines.concat(lines[(key_index + 1)...end_index].select { |line| comment?(line) })
      new_lines.concat(content)
      new_lines << ""
      end_index
    end

    def section_end(lines, key_index)
      key_indent = indent_of(lines[key_index])
      line_index = key_index + 1
      while line_index < lines.length
        line = lines[line_index]
        if line.strip.empty?
          line_index += 1
        elsif comment?(line)
          content_index = next_content_index(lines, line_index)
          break unless content_index && section_line?(lines[content_index], key_indent)

          line_index = content_index
        else
          break unless section_line?(line, key_indent)

          line_index += 1
        end
      end
      line_index
    end

    def section_line?(line, key_indent)
      indent = indent_of(line)
      indent > key_indent || (indent == key_indent && line.lstrip.match?(/\A-(\s|\z)/))
    end

    def next_content_index(lines, line_index)
      ((line_index + 1)...lines.length).find { |index| !lines[index].strip.empty? && !comment?(lines[index]) }
    end

    def comment?(line)
      line.lstrip.start_with?("#")
    end

    def indent_of(line)
      line[/\A */].size
    end

    def plain_yaml_string?(value)
      !value.include?(" ") && YAML.safe_load(value) == value
    rescue Psych::Exception
      false
    end

    def format_yaml_value(key, value)
      case value
      when Hash, Array
        raise Ltr::ConfigurationError, "hyperparameter `#{key}` must be a single value, got #{value.class}"
      when String
        plain_yaml_string?(value) ? value : value.to_json
      when TrueClass, FalseClass, Numeric
        value
      else
        value.to_s
      end
    end
end

# typed: strict
# frozen_string_literal: true

module Fog
  # fog-pages/1 (fog's docs/pages-contract.md): what a page of Glass's says,
  # for another app that was given a link to it — Crew, when somebody pastes a
  # finding into a conversation. A finding in Triage, an app and a monitor are
  # read, each as the console's own brief or list would say it; any other page
  # says so.
  #
  # Who may see it: Glass's sign-in is its whole door, and everybody it lets in
  # sees the whole household's telemetry. Fog only ever names people Glass's
  # sign-in would let in (the poster always among them), so each of them may.
  module Pages
    extend T::Sig

    SPAN = T.let(1.day, ActiveSupport::Duration)
    FINDINGS = 20

    ROUTER = T.let(FogClient::Pages.draw do
      page(%r{\A/triage/(?<id>[A-Za-z0-9_-]+)/?\z}, kind: "finding") do |found, asked|
        said = Pages.finding(found[:id].to_s, asked.query)
        refuse("That finding isn't one Glass knows, or it no longer stands out.", status: 404) if said.nil?
        said.merge(seen_by: asked.readers)
      end
      page(%r{\A/apps/(?<slug>[a-z0-9][a-z0-9-]*)(?:/.*)?\z}, kind: "app") do |found, asked|
        said = Pages.app(found[:slug].to_s, asked.query)
        refuse("No app by that name reports to Glass.", status: 404) if said.nil?
        said.merge(seen_by: asked.readers)
      end
      page(%r{\A/monitors/(?<id>\h{8}-\h{4}-\h{4}-\h{4}-\h{12})/?\z}, kind: "monitor") do |found, asked|
        said = Pages.monitor(found[:id].to_s)
        refuse("There is no such monitor in Glass.", status: 404) if said.nil?
        said.merge(seen_by: asked.readers)
      end
      otherwise "Of Glass, a finding in Triage, an app or a monitor can be read from its link."
    end, FogClient::Pages::Router)

    # A finding's brief, over the range the link names (a day before now
    # without one).
    sig { params(id: String, query: String).returns(T.nilable(T::Hash[Symbol, T.untyped])) }
    def self.finding(id, query)
      household = Household.instance
      subject = Triage::Subject.parse(id)
      return nil if household.nil? || subject.nil?

      window = window(query)
      detail = Triage.detail(household, window: window, subject: subject)
      detail && { title: detail.finding.title, text: Triage::Brief.render(detail, window: window) }
    rescue Query::Invalid
      nil
    end

    # What needs fixing in one app, worst first.
    sig { params(slug: String, query: String).returns(T.nilable(T::Hash[Symbol, T.untyped])) }
    def self.app(slug, query)
      household = Household.instance
      return nil if household.nil?

      context = Query::Context.new(household)
      return nil if context.app_id(slug).nil?

      window = window(query)
      findings = Triage.report(household, window: window, app: slug, context: context).findings.first(FINDINGS)
      lines = [ "What needs fixing in #{slug}, #{window.from.utc.iso8601} → #{window.to.utc.iso8601}, worst first:", "" ]
      lines += findings.map { |one| "- #{one.severity.serialize}: #{one.title} — #{one.summary}" }
      lines << "Nothing stands out." if findings.empty?
      { title: slug, text: lines.join("\n") }
    rescue Query::Invalid
      nil
    end

    sig { params(id: String).returns(T.nilable(T::Hash[Symbol, T.untyped])) }
    def self.monitor(id)
      monitor = Household.instance&.monitors&.find_by(id: id)
      return nil if monitor.nil?

      json = McpSerializer.monitor_json(monitor)
      lines = [ "State: #{json[:state]}#{" since #{json[:state_since]}" if json[:state_since]}", "Condition: #{monitor.condition_text}" ]
      lines << "App: #{json[:app]}" if json[:app]
      lines << "Last value: #{json[:last_value]} at #{json[:last_evaluated_at]}" if json[:last_evaluated_at]
      lines << "Open incident since #{json.dig(:open_incident, :opened_at)}" if json[:open_incident]
      lines << "Last error: #{json[:last_error]}" if json[:last_error]
      lines.push("", json[:description].to_s) if json[:description].present?
      { title: monitor.name, text: lines.join("\n") }
    end

    sig { params(query: String).returns(Triage::Window) }
    def self.window(query)
      params = Rack::Utils.parse_query(query)
      from, to = Mcp::TimeRange.resolve(from: params["from"].presence, to: params["to"].presence, default: SPAN)
      Triage::Window.around(from: from, to: to)
    end
    private_class_method :window
  end
end

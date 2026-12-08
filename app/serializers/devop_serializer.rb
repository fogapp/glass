# typed: strict
# frozen_string_literal: true

# A hand-over to Devop as the console reads it: whether Devop is connected,
# and what Devop answered about the submission (devop's docs/submissions.md)
# — only the fields the console shows, each read for its shape. They are
# another app's words: the console renders them as text, and opens `url`
# only when it is a web address.
module DevopSerializer
  extend T::Sig

  TEXT_LIMIT = 2_000

  sig { params(answer: Devop::Handover::Answer).returns(T::Hash[Symbol, T.untyped]) }
  def self.answer_json(answer)
    submission = answer.submission
    { connected: answer.connected, key: answer.key, submission: submission && submission_json(submission) }
  end

  sig { params(submission: T::Hash[String, T.untyped]).returns(T::Hash[Symbol, T.untyped]) }
  def self.submission_json(submission)
    issue = submission["issue"]
    { state: text(submission["state"]), severity: text(submission["severity"]), submitted_at: time(submission["submitted_at"]),
      last_submitted_at: time(submission["last_submitted_at"]), withdrawn_at: time(submission["withdrawn_at"]),
      issue: issue.is_a?(Hash) ? issue_json(issue) : nil }
  end
  private_class_method :submission_json

  sig { params(issue: T::Hash[String, T.untyped]).returns(T::Hash[Symbol, T.untyped]) }
  def self.issue_json(issue)
    investigation = issue["investigation"]
    fix = issue["fix"]
    { url: web_address(issue["url"]), state: text(issue["state"]), muted: issue["muted"] == true,
      investigation: investigation.is_a?(Hash) ? investigation_json(investigation) : nil,
      fix: fix.is_a?(Hash) ? { state: text(fix["state"]), outcome: text(fix["outcome"]), title: text(fix["title"]), pull_url: web_address(fix["pull_url"]) } : nil }
  end
  private_class_method :issue_json

  sig { params(investigation: T::Hash[String, T.untyped]).returns(T::Hash[Symbol, T.untyped]) }
  def self.investigation_json(investigation)
    report = investigation["report"]
    report = {} unless report.is_a?(Hash)
    { status: text(investigation["status"]), error: text(investigation["error"]), finished_at: time(investigation["finished_at"]),
      summary: text(report["summary"]), cause: text(report["cause"]), classification: text(report["classification"]),
      confidence: text(report["confidence"]) }
  end
  private_class_method :investigation_json

  sig { params(value: T.untyped).returns(T.nilable(String)) }
  def self.text(value) = value.is_a?(String) ? value.truncate(TEXT_LIMIT).presence : nil
  private_class_method :text

  sig { params(value: T.untyped).returns(T.nilable(String)) }
  def self.web_address(value) = value.is_a?(String) && value.match?(%r{\Ahttps?://}i) ? value.truncate(TEXT_LIMIT) : nil
  private_class_method :web_address

  # Unix seconds, as every time the console reads.
  sig { params(value: T.untyped).returns(T.nilable(Float)) }
  def self.time(value)
    value.is_a?(String) ? Time.iso8601(value).to_f : nil
  rescue ArgumentError
    nil
  end
  private_class_method :time
end

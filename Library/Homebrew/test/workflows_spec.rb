# typed: strict
# frozen_string_literal: true

require "open3"
require "yaml"

RSpec.describe "Workflows" do
  before do
    ENV["GITHUB_EVENT_NAME"] = "workflow_dispatch"
    ENV["GITHUB_REPOSITORY"] = "Homebrew/brew"
    ENV["GITHUB_REF_NAME"] = "topic"
    ENV["GITHUB_OUTPUT"] = "/dev/stdout"
    ENV["BEFORE"] = ""
    ENV["PR"] = ENV["PULL_REQUEST"] = "123"
    ENV["HEAD_SHA"] = ""
  end

  sig { params(workflow: String, step_id: String).returns(String) }
  def workflow_script(workflow, step_id)
    step = YAML.load_file(HOMEBREW_LIBRARY_PATH.parent.parent/".github/workflows/#{workflow}.yml")
               .fetch("jobs")
               .values
               .fetch(0)
               .fetch("steps")
               .find { |s| s["id"] == step_id }
    raise "Missing workflow step #{step_id}" unless step

    step.fetch("run")
  end

  sig { params(script: String, head_repository: String, api_status: Integer).returns([T.nilable(Integer), String]) }
  def run_step(script, head_repository, api_status)
    ENV["HEAD_REPOSITORY"] = head_repository
    ENV["API_STATUS"] = api_status.to_s
    stdout, _, status = Open3.capture3("/bin/bash", "-euo", "pipefail", "-c", <<~BASH)
      gh() {
        case "$1 $2" in
          "pr list") echo 123 ;;
          "api repos/Homebrew/brew/pulls/123") echo "$HEAD_REPOSITORY"; return "$API_STATUS" ;;
          "api repos/Homebrew/brew/pulls/123/files") echo "${PR_FILES-}" ;;
          "pr checkout") echo "checkout=$3"; current_branch=topic ;;
          *) exit 1 ;;
        esac
      }
      git() {
        case "$1" in
          branch) echo "${current_branch:-$GITHUB_REF_NAME}" ;;
          diff) printf '%s' "${PUSH_FILES-}" ;;
          rev-list) echo "$UPDATE_COMMIT" ;;
          cat-file|show-ref) return 1 ;;
          add|fetch|checkout) return 0 ;;
          *) exit 1 ;;
        esac
      }
      brew() { exit 0; }
      #{script}
    BASH

    [status.exitstatus, stdout.chomp]
  end

  test_each([
    [".github/workflows/vendor-gems.yml", ""],
    ["Library/Homebrew/dev-cmd/vendor-gems.rb", ""],
    ["Library/Homebrew/Gemfile.local", ""],
    ["Library/Homebrew/Gemfile.lock", "checkout=123\nbranch=topic"],
  ]) do |file, expected|
    it "checks the push to #{file} even when the PR changes the lockfile" do
      ENV["GITHUB_EVENT_NAME"] = "push"
      ENV["BEFORE"] = "previous"
      ENV["PUSH_FILES"] = file
      ENV["PR_FILES"] = "Library/Homebrew/Gemfile.lock"
      expect(run_step(workflow_script("vendor-gems", "push-target"), "Homebrew/brew", 0)).to eq([0, expected])
    end
  end

  test_each([
    ["push", "Library/Homebrew/attestation.rb", "checkout=123"],
    ["push", "Library/Homebrew/Gemfile.lock", "checkout=123\nbranch=topic"],
    ["workflow_dispatch", ".github/workflows/vendor-gems.yml", "checkout=123"],
    ["workflow_dispatch", "Library/Homebrew/dev-cmd/vendor-gems.rb", "checkout=123"],
    ["workflow_dispatch", "Library/Homebrew/Gemfile", "checkout=123\nbranch=topic"],
    ["schedule", "", "branch=vendor-gems-update"],
  ]) do |event, file, expected|
    it "chooses the vendor-gems push target for #{event} with PR file #{file.inspect}" do
      ENV["GITHUB_EVENT_NAME"] = event
      ENV["GITHUB_REF_NAME"] = "main" if event == "workflow_dispatch"
      ENV["PR"] = "" if event != "workflow_dispatch"
      ENV["PR_FILES"] = file
      expect(run_step(workflow_script("vendor-gems", "push-target"), "Homebrew/brew", 0)).to eq([0, expected])
    end
  end

  test_each([
    ["", ""],
    ["abc123", "ahead=true"],
  ]) do |commit, expected|
    it "checks whether a scheduled run still needs a PR with outstanding commit #{commit.inspect}" do
      ENV["GITHUB_EVENT_NAME"] = "schedule"
      ENV["UPDATE_COMMIT"] = commit
      expect(run_step(workflow_script("vendor-gems", "commit"), "Homebrew/brew", 0)).to eq([0, expected])
    end
  end

  test_each([
    ["Homebrew/brew", 0, 0],
    ["contributor/brew", 0, 1],
    ["Homebrew/other", 0, 1],
    ["null", 0, 1],
    ["Homebrew/brew", 1, 1],
  ]) do |head_repository, api_status, expected|
    it "checks vendor-gems for #{head_repository} with API status #{api_status}" do
      script = workflow_script("vendor-gems", "push-target")
      expect(run_step(script, head_repository, api_status).first).to eq(expected)
    end

    it "allows tap-new-publish for #{head_repository} with API status #{api_status}" do
      script = workflow_script("tap-new-publish", "pull_bottles")
      expect(run_step(script, head_repository, api_status).first).to eq(0)
    end
  end
end

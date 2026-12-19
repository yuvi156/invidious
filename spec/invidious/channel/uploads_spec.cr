require "../../parsers_helper"
require "../../../src/invidious/channels/uploads"

private def upload(id : String, age = 0)
  SearchVideo.new({
    title:              id,
    id:                 id,
    author:             "Test",
    ucid:               "UCtest",
    published:          Time.utc(2026, 1, 1) - age.hours,
    views:              100_i64,
    description_html:   "",
    length_seconds:     10,
    premiere_timestamp: nil,
    author_verified:    false,
    author_thumbnail:   nil,
    badges:             VideoBadges::None,
  })
end

Spectator.describe Invidious::Channels::Uploads do
  it "combines advertised tabs without fetching older pages or repeating IDs" do
    calls = [] of String
    uploads = Invidious::Channels::Uploads.new(["shorts", "videos", "streams", "home"]) do |tab, token|
      calls << tab
      raise "unexpected continuation" if token
      items = [upload("shared"), upload(tab, calls.size)] of SearchItem
      {items, "next"}
    end

    expect(uploads.recent { {} of String => Time }.map(&.id)).to eq(["shared", "videos", "streams", "shorts"])
    expect(calls).to eq(["videos", "streams", "shorts"])
  end

  it "handles channels without any uploads" do
    uploads = Invidious::Channels::Uploads.new(["home"]) do |_, _|
      raise "no tab should be requested"
      {[] of SearchItem, nil}
    end
    expect(uploads.recent { {} of String => Time }).to be_empty
  end

  it "ignores non-video items and empty IDs" do
    uploads = Invidious::Channels::Uploads.new(["shorts"]) do |_, _|
      {[ProblematicTimelineItem.new(Exception.new), upload(""), upload("short")] of SearchItem, nil}
    end
    expect(uploads.recent { {} of String => Time }.map(&.id)).to eq(["short"])
  end

  it "follows short pages and stops when a continuation repeats" do
    calls = [] of String?
    uploads = Invidious::Channels::Uploads.new(["videos"]) do |_, token|
      calls << token
      raise "repeated request" if calls.size > 2
      {[upload(token || "first")] of SearchItem, "second"}
    end
    ids = [] of String
    uploads.each_page(true) { |page| ids.concat(page.map(&.id)) }
    expect(ids).to eq(["first", "second"])
    expect(calls).to eq([nil, "second"])
  end

  it "merges the newest 15 entries across tabs" do
    uploads = Invidious::Channels::Uploads.new(["videos", "streams"]) do |tab, _|
      items = [] of SearchItem
      20.times { |i| items << upload("#{tab}-#{i}", i * 2 + (tab == "streams" ? 1 : 0)) }
      {items, nil}
    end
    videos = uploads.recent { {} of String => Time }
    expect(videos.size).to eq(15)
    expect(videos.last.id).to eq("videos-7")
  end

  it "uses stored dates to order undated Shorts and removes placeholder premiere dates" do
    short = upload("short")
    short.published = Time.unix(0)
    short.premiere_timestamp = Time.unix(0)
    uploads = Invidious::Channels::Uploads.new(["shorts"]) do |_, _|
      {[short, upload("regular")] of SearchItem, nil}
    end
    saved = Time.utc(2025, 1, 1)
    videos = uploads.recent { {"short" => saved} }
    expect(videos.last.id).to eq("short")
    expect(videos.last.published).to eq(saved)
    expect(videos.last.premiere_timestamp).to be_nil
    expect(uploads.recent { {} of String => Time }.first.published).to be > Time.unix(0)
  end

  it "extracts a channel upload from an InnerTube continuation response" do
    data = JSON.parse(<<-JSON).as_h
      {"onResponseReceivedActions":[{"appendContinuationItemsAction":{"continuationItems":[
        {"videoRenderer":{"videoId":"sampleVideo","title":{"simpleText":"Example"},
          "publishedTimeText":{"simpleText":"2 hours ago"},"lengthText":{"simpleText":"3:14"},
          "viewCountText":{"simpleText":"1,234 views"}}},
        {"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"next"}}}}
      ]}}]}
      JSON
    uploads = Invidious::Channels::Uploads.new(["videos"]) do |_, token|
      raise "unexpected second page" if token
      extract_items(data, "Test", "UCtest")
    end
    video = uploads.recent { {} of String => Time }.first
    expect(video.id).to eq("sampleVideo")
    expect(video.ucid).to eq("UCtest")
    expect(video.author).to eq("Test")
    expect(video.length_seconds).to eq(194)
    expect(video.views).to eq(1234_i64)
  end

  it "keeps Shorts when the view count is missing" do
    data = JSON.parse(<<-JSON).as_h
      {"appendContinuationItemsAction":{"continuationItems":[
        {"richItemRenderer":{"content":{"shortsLockupViewModel":{
          "onTap":{"innertubeCommand":{"reelWatchEndpoint":{"videoId":"test-short"}}},
          "overlayMetadata":{"primaryText":{"content":"Example Short"}}
        }}}}
      ]}}
      JSON
    items, _ = extract_items(data, "Test", "UCtest")
    short = items.first.as(SearchVideo)
    expect(short.id).to eq("test-short")
    expect(short.views).to eq(0_i64)
  end

  it "does not allow undated Shorts to displace the entire feed" do
    uploads = Invidious::Channels::Uploads.new(["videos", "shorts"]) do |tab, _|
      items = [] of SearchItem
      15.times do |i|
        video = upload("#{tab}-#{i}", i)
        video.published = Time.unix(0) if tab == "shorts"
        items << video
      end
      {items, nil}
    end
    videos = uploads.recent { {} of String => Time }
    expect(videos.size).to eq(15)
    expect(videos.count(&.id.starts_with?("videos-"))).to eq(10)
  end
end
